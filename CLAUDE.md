# Stratigraphic name verification — project context

Full design: `strata-name-verification-plan.md` (read it first).
Phase 2 (per-name language check) is implemented; Phase 3 is partly built (offline pieces only; see below).

## Conventions
- Write code in **Perl**. Avoid Python unless a task genuinely needs a Python-only library.
- Run tests with `prove t/` (Test::More). Non-core dependency: Text::CSV.

## Input facts not stated in the plan
- **Rank words are stripped from names** in the input; rank lives only in the `rank`
  column. Don't expect "Formation", "Group" etc. inside `name`.
- `Additional_stratigraphic_terms_for_the_language_check_routine` holds term lists
  (%is_rock_type, %is_null) extracted from the real dataset. They are merged into
  `lib/StratLang.pm`.

## Phase 2: `lib/StratLang.pm`
`check_language($name, cc => $cc)` returns a class:
- `NON_ENGLISH` — translate. Needs a foreign lithology word, adjective, German
  compound (*kalk, *schiefer, X-Formation) or the Romance word-order pattern
  (generic word + de/du/di, e.g. "Lignites du X").
- `ENGLISH_FOREIGN_PLACE` — foreign function words only ("Rio de la Plata"). The
  foreign part is the place name. **Do not translate** (user decision).
- `ENGLISH`, `SIMPLE` — no translation.

Other decisions:
- Country code is used only to break ties between non-English languages, never to
  decide English vs non-English. Diacritics alone never make a name non-English.
- Languages: en, fr, de, es, it (Catalan "calcàries" filed under es).
- The user's 1/2/3 codes were split per language; value-3 words (gypsum, lignite,
  phosphorite) are "shared" and count for neither side except in the word-order rule.
- Deliberately excluded: `congeria` (a genus name), `høj`/`hoj` (Danish, kept neutral);
  "marine", "calcarenites", "bank", "bunter", "loss" removed from foreign lists
  because they misfire on English/British names.
- Result also has `informal` (unnamed/unknown/undifferentiated…) and `generic_typos`
  (formtation, limesetone, limstone, siltsone → corrections; a Phase 4 fast path).
  "chalke" is treated as English but not as a typo (unconfirmed).

`find_positional_modifier($name, $lang)` finds Upper/Middle/Lower (+ uppermost,
lowermost, basal) and fr/de/es/it equivalents and returns the stripped form, for the
Section 3 both-forms search. Top/Base/Bottom are not included (open question).

`lang_profile.pl input.csv --out annotated.csv` gives a per-country summary
(answers the plan's open Question 10) and a per-row CSV with evidence.
## Phase 3 (offline pieces built; LLM/DB orchestration not yet)
Modules in `lib/`, each with a test in `t/`, all runnable with no network:
- `StratRank` — `SGp/Gp/SubGp/Fm/Mbr/Bed` -> full names.
- `StratCountry` — bundled ISO-3166 table (249 codes + `XK`), `country_info`, `country_terms`
  (name + adjective + alternates, for the hard-filter prompt). Every territory is its own entry.
- `StratAge` — `age_tier($given_bottom, $given_top, $hit_bottom, $hit_top, period_of => sub)`.
  Defaults chosen where the plan was silent:
  - Era boundaries are provisional constants (66 / 251.9 / 538.8 Ma; a boundary age belongs to
    the younger era). Replace with lookups against the interval-age DB when it is reachable.
  - Each bound uses the threshold of the era of its own *given* age, so ranges straddling an
    era boundary get per-bound thresholds.
  - "Close" means `<=` threshold; tier 3 requires no overlap AND both bounds `>` threshold.
  - Precambrian needs period names: returns `status => 'needs_period_lookup'` unless a
    `period_of` callback is supplied (do not guess period boundaries in code).
  - **Confirmed refinement: containment is asymmetric.** If the given range is fully nested
    inside the hit's range (given tighter/more precise than what the hit supports), that's
    tier 1 (clean) unconditionally — no per-bound threshold check, no period lookup, no
    matter how far apart the bounds are. A precise given age sitting inside a broader,
    less-specific hit range isn't a discrepancy with the given age; it's just the hit being
    vague. Only the reverse — the given range being LOOSER than (extending beyond) what the
    hit actually supports — goes through the existing per-bound closeness check and can be
    flagged Age suspect (or, if egregious, tier 3). Checked first in `age_tier`, before the
    era/period logic, since it never needs one. Caught via the live Hell Creek Formation test
    (Section on `StratStep1` below): given 68–66 Ma nested inside a hit's 72.2–66 Ma
    (Maastrichtian) is now correctly clean, not merely "close enough" by chance.
- `StratHTTP` — per-service paced (1 s, measured from end of the previous response) JSON GET
  with exponential backoff (retries on 429/5xx/transport errors). Transport/sleep/clock injectable.
- `StratSources` — `s2_search` (phrase-quoted title/abstract search) and `xdd_snippets`
  (full-text), both returning normalized hits `{source,title,text,authors,venue,year,doi,url}`.
  The Semantic Scholar key is read from env `S2_API_KEY`; never hardcode or commit it.
- `t/fixtures/xdd_*.json` are real captures. `s2_search.json` is hand-written from the
  documented shape (unauthenticated capture got HTTP 429); replace with a real capture.
- `StratIntervalDB` — the interval-age lookup (Section 11 Q3), backed by MariaDB's
  `pbdb.interval_data` (early_age/late_age there — same bottom/top semantics as the input
  CSV, despite the plan text implying literal `bottom_age`/`top_age` column names; not the
  case). Loads the whole table into memory once (small, read-only for this pipeline) and
  does `lookup_age` (exact, case-insensitive), `period_of` (narrowest containing interval —
  wire as `StratAge::age_tier`'s `period_of` callback), and `overlapping_intervals`
  (reverse lookup for Step 1b) as pure-Perl computations from there; inject `rows` in tests,
  no DB needed. Filters to the standard chronostratigraphic `scales.scale_rank`s
  (period/system, epoch/series, age/stage, etc.) when loading from a live DB — about 1,000
  of the table's 1,769 rows are magnetostratigraphic chrons / biostrat zones (e.g.
  `C32r.1n`, `G. cretacea PRZ`) under scale_nos with no entry in `scales` at all; real
  chronostrat names are ~692 rows. Default connection: `pbdb`@`127.0.0.1:3306` (or
  `STRAT_DB_{HOST,PORT,NAME,USER,PASSWORD}`), user/password `pbdbuser`/`floop` — the same
  dev credentials already checked into `frontend/pbapi/config.yml`, not a secret.
- `StratAgeTool` — the `lookup_age` Ollama tool-calling contract: `tool_schema()` for the
  request's `tools` array, `call_lookup_age($db, \%args)` for the dispatch (wraps
  `StratIntervalDB::lookup_age`). A miss or missing argument returns a clean
  `{found=>0,error=>...}`, never dies — per Section 7, a bad/hallucinated interval name from
  the model must not be fatal. `register_on($ollama, $db)` wires the handler into a
  `StratOllama` client and returns the schema list to pass as `tools` — the one call needed
  to get a working `lookup_age` tool.
- `StratStep1b` — the interval-enriched retry (Section 2 Step 1b). `candidate_intervals`
  is the reverse lookup; `search_with_interval_retry(name,bottom,top,db,search)` tries
  "$name $interval" for each candidate (narrowest span first) via an injected `search`
  callback, stopping at the first hit — reusable as-is for retrying a Step 2 misspelling
  candidate, not just the original name.
- `StratOllama` — plain `/api/chat` client (no pacing/backoff; local calls are cheap and
  unrate-limited, per Section 7, unlike `StratHTTP`) plus a tool-calling loop: `run()` sends
  messages+tools, dispatches any `tool_calls` in the response to a `register_tool`-registered
  handler, appends the assistant's tool-call message and a `{role=>tool}` result message per
  call, and calls again until the model answers with no further tool calls. An unregistered
  tool name gets a clean `found=>0` error (not a die); a model stuck calling tools forever
  dies with a distinct error after `max_tool_rounds` (default 6) rather than looping. Ollama
  0.34.4 confirmed: `message.tool_calls[].function.arguments` arrives pre-decoded (not a JSON
  string) and a tool-result message is `{role=>"tool", content=>"<JSON string>"}` — no
  `tool_call_id` needed to correlate. Verified live end-to-end (real `llama3.1:8b` +
  `lookup_age` + live MariaDB), both a hit and a hallucinated-name miss.
  `chat()` also takes `format => $json_schema` for schema-constrained output (Section 7).
  **Confirmed empirically: never pass `tools` and `format` in the same call** — with both
  present the model skips calling the tool and just fabricates a schema-conforming value
  from memory (tested live: asked for the Campanian's age with both `tools` and `format` set,
  it returned `{bottom_age:83.6, top_age:72.1}` without a tool call — the real value is
  72.2). Run the tool-calling loop first (no `format`), then issue a separate, tool-free
  `format`-constrained call once the model is done using tools. `run()` also accepts
  `tool_log => \@log` (collects `{tool,args,result}` per dispatched call — the
  code-authoritative result, e.g. a real DB lookup, not anything the model later restates in
  prose) and `messages_out => \@out` (the full transcript, for a caller that wants to keep
  the conversation going into a follow-up `format`-constrained call).
- `StratStep1` — Step 1's search-and-judge (Section 2/8), the first piece to actually use the
  LLM for literature judgment rather than a factual Q&A. `fetch_hits` combines `s2_search` +
  `xdd_snippets` (S2 first). `judge_hit($ollama,$tools,$hit,%ctx)` runs a two-phase LLM
  interaction per hit: phase A is a tool round (system+user prompt, `lookup_age` available)
  where the model identifies any interval(s) the hit references and looks up their real
  range rather than recalling one; phase B is a `format`-constrained follow-up call (no
  tools, per the note above) asking for a structured judgment —
  `sufficient_context`/`about_this_unit`/`country_match` (given/other/none)/
  `country_mentioned`/`rank_stated_in_hit`/`notes` — with one corrective retry on malformed
  output and a distinct `pipeline_error` (never a silent real classification) if that also
  fails, per Section 7. The hit's age tier is computed in code from phase A's captured
  `lookup_age` tool results (union of every resolved interval's range — deliberately the
  broadest reasonable reading when a hit spans several named intervals), never from anything
  numeric the model writes in prose. `verify_step1(%args)` aggregates hit judgments: stops at
  the first hit that's in-context, about the right unit, passes the country hard filter,
  isn't age-tier-3, and (in `rank_mode=>'strict'`, the multi-rank-row case) explicitly
  attests this exact rank — one verified hit is enough (Section 8). Country-mismatched but
  otherwise appropriate hits are collected (`country_mismatch`) rather than stopping the
  search, for a future Wrong-Country/cross-border step to use — not decided here. A
  `rank_mode=>'soft'` (singleton) confirming hit with an explicitly different stated rank
  surfaces as `rank_correction_candidate`, but isn't auto-applied: the plan's bar for a real
  rank correction ("solid, consistent evidence, not a single ambiguous signal") is stronger
  than what one Step 1 hit alone establishes. Verified live end-to-end against real
  `llama3.1:8b` + live MariaDB with a genuine Hell Creek Formation hit plus an Australian
  homonym and an off-topic decoy: correctly recognized the US context, called `lookup_age`
  for "Maastrichtian" instead of guessing a number, computed tier 1, and returned Valid
  without needing the other two hits. Also verified against real Semantic Scholar (with a
  real `S2_API_KEY`) + xDD search results, not just hand-crafted hits.
  **Prompt-tuning finding (worth remembering for the Section 9 evaluation pass):** on a real
  paper giving precise radiometric ages (~66.85-66.93 Ma) for the Hell Creek Formation
  without naming a stage, the model's first instinct was to call `lookup_age("Cenozoic")`
  (66-0 Ma) rather than a tighter interval -- technically not wrong (the number is inside
  Cenozoic) but far too broad, and it pushed a clean match into "Age suspect" (tier 2, since
  the wide era range fails the top-bound closeness check) purely from interval-choice
  imprecision, not from any real discrepancy in the underlying data (the paper's own dates
  are within the Maastrichtian, 72.2-66 Ma, which given 68-66 Ma is a clean tier-1 match).
  Fixed by tightening `_system_prompt` in `StratStep1.pm`: explicitly prefer a stage/epoch
  over the broader period/era containing it, and when the hit gives only a bare number or a
  boundary (e.g. "the K-Pg boundary") without naming a stage, use domain knowledge to work
  out which specific stage that falls in rather than settling for the containing era.
  Re-ran the identical real hit after the change: it now calls `lookup_age("Maastrichtian")`
  and gets a clean tier-1 Valid. If broad-era-over-specific-stage misses show up again during
  a larger evaluation sample, this is the prompt section to revisit.

**Environment ready (confirmed 2026-09-24):** on the dev machine (perlbrew perl 5.42.2),
`IO::Socket::SSL` (2.085), `Net::SSLeay` (1.94), `DBI` (1.643), `DBD::MariaDB` (1.24), and
`Text::CSV` (2.06) are all installed. Docker is running with `paleobiodb_ollama_1` (Ollama API
on :11434, `llama3.1:8b` already pulled) and `paleobiodb-mariadb-1` (:3306, accepting
connections) both up. No remaining environment blockers for Phase 3's LLM/DB orchestration.

## Next steps
- Step 1's search-and-judge (`StratStep1`) is built, tested, and verified live — see above.
  `verify_step1` covers: country hard filter, contextual appropriateness, the three-tier age
  check via `lookup_age`, singleton (soft) vs. multi-rank-row (strict) rank checking, and
  Section 7's malformed-output retry/pipeline_error handling. `search_with_interval_retry`
  (`StratStep1b`) can now be given a real `search` callback built from `StratStep1::fetch_hits`
  + `verify_step1` (currently only exercised with stubs in tests).
- Not yet built: Wrong Country's actual determination (this row's country vs. a coincidental
  homonym vs. a legitimate cross-border concept group — `StratStep1::verify_step1` already
  collects the raw `country_mismatch` evidence a Wrong-Country step would need, but doesn't
  decide it); the positional-modifier both-forms search and swapped-prefix check
  (`find_positional_modifier` exists in `StratLang`, but nothing calls it both-forms yet);
  Step 2's misspelling-candidate generation; the per-concept-group Step 2b/2c reconciliation
  pass and its resumable-checkpoint output writer. No live orchestration has been run over
  more than a handful of hand-crafted test names yet — worth trying a batch of real rows from
  the CSV next, once it's available (see Phase 2 notes below on `lang_profile.pl`).
- Run `lang_profile.pl` on the real CSV (see Phase 2 notes above).
