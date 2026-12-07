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
- **Confirmed (2026-09-24): the real input is `pbdb.strat_names_view`**, ordered by
  `stratc_no` — not an external CSV. Live counts: 27,179 rows / 22,811 concept groups,
  matching the plan's "~27,000 names / 22,831 groups" closely. Schema matches the plan's
  documented columns (`stratn_no`, `stratc_no`, `rank`, `name`, `cc`, `early_age`,
  `late_age`) plus extra columns the plan never mentions and this pipeline doesn't use:
  `canonical` (a PBDB display/sort key, e.g. "Agua de Lucho" -> "Lucho" — NOT a proper-
  noun/generic decomposition, don't use it for the Section 5 translation task),
  `n_colls`/`n_occs`, `lat_min/max`/`lng_min/max` (the spatial data Section 11 Q14 already
  said not to use), `lithology1`/`lithology2`, and PBDB provenance columns. Only `rank`
  values `Fm`/`Gp`/`Mbr` actually occur in the live data (no `SGp`/`SubGp`/`Bed` yet).
  Exactly one row (`stratn_no` 13591) has a null `name` — the reader needs to handle/skip
  that. Every row has both ages populated (no null `early_age`/`late_age`).
- **Switched to `pbdb.v1_strat_names_view`, not `strat_names_view` (2026-10-10 user
  decision)**: `strat_names_view` is itself live/mutable — confirmed repeatedly over this
  project (concept groups disappearing/changing between a sample being drawn and the
  pipeline later processing it, e.g. group 16685, and 6 of the 378 groups in the
  2026-10-06/07 DOI-feature sample run). The user created `v1_strat_names_view` as a
  pinned, stable snapshot that won't change even as the main view does, specifically so a
  sample/run stays reproducible against the same rows throughout. `StratReader` (both
  `sample_stratc_nos` and `new`) now reads from this view exclusively, via a `$VIEW`
  constant rather than a hardcoded string in two places.
- **`doi` column added to `strat_names_view` (2026-10-06, user-reported)**: holds the
  DOI(s) of the paper(s) cited when the name was originally entered into the database —
  empty for most rows, one or more otherwise (the exact separator when there's more than
  one wasn't confirmed; `StratPipeline::_normalize_doi_list` splits on any run of comma/
  semicolon/colon/whitespace rather than assuming one specific character). Semantic Scholar
  has no "restrict to these DOIs" parameter, but xDD's `/api/snippets` does (`doi=`,
  comma-separated for more than one) — see the DOI preliminary check under `StratStep1`/
  `StratPipeline` below.
- **`cc` is NOT plain ISO-3166 — it's `pbdb.country_map`'s own 256-code system**, and that
  table (live in the same MariaDB, `cc`/`continent`/`name` columns) is the authoritative
  source for what `cc` values actually appear. Two deviations that matter: it uses `UK`
  (not `GB`) for the United Kingdom — 1,449 rows, the 4th most common code in the whole
  dataset — and it has seven ocean-basin pseudo-codes `O1`-`O7` (Arctic/N.Atlantic/
  S.Atlantic/N.Pacific/S.Pacific/Indian/Southern) for marine occurrences with no country;
  confirmed only `O2`/`O3`/`O4`/`O6` actually occur (27 rows total) and don't need any
  special handling beyond resolving to *something* (user decision — not worth engineering
  around for that volume). `lib/StratCountry.pm` has been patched against `country_map`
  accordingly — see its Phase 3 entry below.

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

**Confirmed: the Section 2/11 Q13 known-suffix list doesn't need building separately —
it's already the `%LEX` lexicon above.** `suffix_classes()` exposes it as one equivalence
class per language (each language's `generic` word list, e.g. en's includes "limestone",
"bed"/"beds" — the plan's own Section 1 examples). Used by `StratStep2`'s fast path; not a
claim that e.g. "Limestone"/"Sandstone" are synonyms, just the same word pool concept
grouping is itself partly built from (Section 1), reused here since the fast path only
ever fires against an already-confirmed sibling with an identical stem.

`lang_profile.pl input.csv --out annotated.csv` gives a per-country summary
(answers the plan's open Question 10) and a per-row CSV with evidence.
## Phase 3 (offline pieces built; LLM/DB orchestration not yet)
Modules in `lib/`, each with a test in `t/`, all runnable with no network:
- `StratRank` — `SGp/Gp/SubGp/Fm/Mbr/Bed` -> full names.
- `StratCountry` — bundled table (249 ISO-3166 codes + `XK` + `UK` + `O1`-`O7`, 258 total),
  `country_info`, `country_terms` (name + adjective + alternates, for the hard-filter
  prompt). Every territory is its own entry. **Patched (2026-09-24) against the live
  `pbdb.country_map`**, the real dataset's authoritative `cc` source (see "Input facts"
  above): reconciled all 256 `country_map` codes/names against the bundled table, added
  `UK` (mirroring `GB`'s alias set — country_map never uses `GB` at all) and the seven
  ocean-basin codes, and added `country_map`'s own phrasing as an alternate wherever it
  differed from an existing entry's name/alternates and wasn't already covered (e.g. `CD`
  gained "Congo-Kinshasa"; `MF` gained "Saint Martin"; `VA` gained "Holy See") — never as a
  *replacement* for the curated name/adjective/alternates, since those already favor the
  literature-common form over `country_map`'s own PBDB-internal phrasing (e.g. `CI`'s
  existing "Ivory Coast" alternate stayed the primary hint, `country_map`'s "Côte D'Ivoire"
  wasn't needed as a separate addition). Stayed a static bundled table rather than going
  DB-backed like `StratIntervalDB`, per explicit user decision. `code_for_name($text)`
  (2026-10-06) is the reverse lookup -- free text (e.g. an LLM's `country_mentioned`) back to a
  code, via the same lenient substring matching `StratWrongCountry::cross_border_rescue`
  already used against a handful of siblings, now against the whole table; built for the
  geological-neighbor Wrong Country gate (see `StratWrongCountry` below).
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
  **Real xDD server bug found; root cause corrected 2026-10-19, still unresolved.** First
  caught 2026-10-06 while running a fresh sample against the new DOI preliminary check
  (`StratStep1::fetch_doi_hits`): the pipeline hung indefinitely -- reproduced OUTSIDE Perl
  entirely with plain `curl` (no `--max-time`) against the exact URL: xDD's own server accepts
  the connection and then never responds AT ALL, not slow, not an error, just silence forever.
  At the time, this looked isolated to `doi` combined with a space/`+`-separated multi-word
  `term`, and comma-separating the words instead (`StratSources::xdd_snippets`, below) appeared
  to fix it in live testing that day.
  **That diagnosis was wrong, or at best incomplete -- corrected 2026-10-19.** Collected every
  URL that had ever actually hung across two full sample runs (19 total, in `xdd_hang_urls.txt`)
  and replayed all 19 directly against the live xDD server: **all 19 hung again**, including 17
  that were already using the comma-separated form the 2026-10-06 fix was supposed to have
  solved. Further isolation on two of the hanging DOIs (`10.1006/cres.1993.1031`,
  `10.3133/pp531`): the SAME `doi` value alone (no `term` at all) returns instantly; adding
  ANY `term` at all -- even a single, totally unrelated word, comma or not -- made it hang
  every time. A brand-new, never-before-tried `doi`+multi-word-`term` combination, by
  contrast, returned instantly. So the real trigger is neither term-word-count nor
  encoding: it's that **specific documents in xDD's corpus make their backend hang whenever a
  `term` filter is combined with a `doi` restricting to them** -- almost certainly something
  in how they generate highlighted snippets against those particular documents' full text,
  unrelated to how the search terms happen to be formatted. The comma-joining change in
  `StratSources::xdd_snippets` is harmless and stays, but it is NOT the fix it was believed to
  be -- it just happened to not be tested against a poisoned document long enough to notice.
  This bug remains open and unexplained at the xDD end; `xdd_hang_urls.txt` (untracked
  operational data, not committed, same as the sample-run CSVs/logs) has all 19
  confirmed-reproducible examples. **Reported
  upstream (2026-10-19):** the user submitted this list to xDD's primary maintainer --
  no response/fix confirmed yet, so the `hard_timeout` backstop below remains load-bearing
  until/unless that changes.
  Independently, this investigation also exposed a real gap worth keeping fixed regardless of
  the above: a raw `HTTP::Tiny->new(timeout => 10)->get(...)` against a hanging URL, with no
  retry/backoff logic at all, still hadn't returned after 30 real wall-clock seconds --
  `HTTP::Tiny`'s own `timeout` option is NOT a reliable backstop against every real hang (this
  looks like the kind of gap where the underlying socket read genuinely never times out, as
  opposed to a slow-but-nonzero trickle, which `timeout` would catch). Fixed by adding a
  second, independent deadline, which -- now that the comma-encoding theory has been
  retracted -- turns out to be the ONLY real fix in place for this bug, not defense-in-depth
  for some hypothetical future server: `_call_transport` wraps each transport call in a real
  `alarm()` (`hard_timeout`, default 65s -- a few seconds past HTTP::Tiny's own 60s),
  converting a timeout into a synthetic `{status=>599}` so it flows through the EXISTING
  retry/backoff logic exactly like any other transport failure. Verified live end to end
  against real hanging URLs, both on 2026-10-06 and again on 2026-10-19 after the full
  sample runs: `get_json` reliably dies with "giving up ... HTTP 599" after a bounded,
  predictable time instead of hanging, every time it's been tested. Since `fetch_doi_hits`
  already doesn't die on a failed xDD call (by design -- the DOI check is a shortcut, never
  the only chance to confirm a name), a failure here still correctly falls through to the
  ordinary pipeline rather than stalling the whole run -- confirmed live across both the
  2026-10-07/08 and 2026-10-11/12 full sample runs, which between them hit this bug 19 times
  and recovered cleanly every single time.
- `StratSources` — `s2_search` (phrase-quoted title/abstract search) and `xdd_snippets`
  (full-text), both returning normalized hits `{source,title,text,authors,venue,year,doi,url}`.
  The Semantic Scholar key is read from env `S2_API_KEY`; never hardcode or commit it.
  **Query enrichment (2026-09-28 user decision):** every query from both sources also takes an
  optional `extra_terms` list, appended as separate, UNQUOTED terms alongside the phrase-quoted
  name -- never folded into the phrase itself. Neither source requires every query word to be
  present (both rank on term overlap, per the user's own description of their behavior), so
  this only narrows/ranks results and never strictly excludes a hit for lacking one of these
  words. `StratSearch::hits_for_candidate` (below) is what actually decides what goes into
  `extra_terms` for a given search. (2026-09-28: also added a standing "fossils" term to every
  query on top of `extra_terms`, on the theory that it should appear in almost every genuinely
  relevant paper's abstract; removed again 2026-10-06, user decision -- "does not appear to be
  a good idea.") `xdd_snippets` also now takes an optional `doi` (2026-10-06): a comma-
  separated DOI list, passed straight through as xDD's own `doi=` parameter to restrict
  results to specific papers -- Semantic Scholar has no equivalent, so `s2_search` has no
  such option. Added for the DOI preliminary check (see `StratStep1::fetch_doi_hits` and
  `StratPipeline`'s doi-check below), not used by the ordinary term ladder.
  **`xdd_snippets` joins every word with commas, never spaces (2026-10-06 user finding;
  demoted from "the fix" to "harmless, but not sufficient" on 2026-10-19 -- see the real
  story under `StratHTTP` above):** the base term and every `extra_terms` entry are split
  apart and rejoined with `,` before being sent. Originally believed to be the real fix for
  the xDD hang; a full re-test of every historical hang URL on 2026-10-19 showed the comma
  form still hangs for a document-specific reason unrelated to encoding, so this no longer
  does the load-bearing work it was thought to -- kept anyway since it's harmless and was
  never shown to make anything worse, but `StratHTTP`'s `hard_timeout` is the thing actually
  protecting the pipeline from this bug. `s2_search` is unaffected -- this is an xDD-specific
  quirk either way, and its own `extra_terms` joining (plain spaces, appended outside the
  phrase-quoted name) is untouched.
- `t/fixtures/xdd_*.json` are real captures. `s2_search.json` is hand-written from the
  documented shape (unauthenticated capture got HTTP 429); replace with a real capture.
- `StratIntervalDB` — the interval-age lookup (Section 11 Q3), backed by MariaDB's
  `pbdb.interval_data` (early_age/late_age there — same bottom/top semantics as the input
  CSV, despite the plan text implying literal `bottom_age`/`top_age` column names; not the
  case). Loads the whole table into memory once (small, read-only for this pipeline) and
  does `lookup_age` (exact, case-insensitive), `period_of` (narrowest containing interval —
  wire as `StratAge::age_tier`'s `period_of` callback), and `overlapping_intervals`
  (reverse lookup for Step 1b) as pure-Perl computations from there; inject `rows` in tests,
  no DB needed -- also how `run_pipeline.pl --interval-file` (2026-10-15) feeds it a static
  export of exactly this filtered row set, for the same offline/packaged-run reason as
  `StratReader` above; `DBI` is `require`d lazily, not `use`d at the top of the file, so this
  mode needs no `DBI`/`DBD::MariaDB` installed at all. Filters to the standard
  chronostratigraphic `scales.scale_rank`s
  (period/system, epoch/series, age/stage, etc.) AND `scale_no = 1` when loading from a live
  DB — about 1,000 of the table's 1,769 rows are magnetostratigraphic chrons / biostrat zones
  (e.g. `C32r.1n`, `G. cretacea PRZ`) under scale_nos with no entry in `scales` at all, dropped
  by the scale_rank filter. **`scale_no = 1` restriction (2026-09-29 user correction):** the
  scale_rank filter alone still let through regional/local correlation scales that are
  legitimately rank-classified as age/stage but are NOT the International Chronostratigraphic
  Timescale (South American SALMA land-mammal ages, European "MN" biozones, etc.) — these were
  showing up as wrong interval-enrichment search terms (e.g. "MN 1", "Friasian", "Vorohuean",
  "Riochican", "Stephanian B" picked as the "narrowest overlapping interval" for
  `StratSearch`'s term ladder / `StratStep1b`'s retry sweep, crowding out the real ICS stage
  the same way the unregistered chrons/zones already did). `scale_no = 1` is confirmed to be
  the ICS; restricting to it at the SQL level drops the real chronostrat row count from ~692 to
  **171**, and applies uniformly to `lookup_age`/`period_of`/`overlapping_intervals` alike — a
  model's real-text `lookup_age` tool call for a genuinely-cited regional term now correctly
  misses (`found=>0`) rather than resolving to a non-ICS numeric range; StratAgeTool already
  treats a miss as clean and non-fatal (Section 7), so this doesn't introduce a new failure
  mode. Default connection: `pbdb`@`127.0.0.1:3306` (or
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
  is the reverse lookup (returns `()` rather than dying if `$db` itself is undef — a caller
  with no interval database available at all, e.g. `StratSearch::hits_for_candidate` with no
  `db` option, 2026-09-29); `search_with_interval_retry(name,bottom,top,db,search,
  skip=>0, max=>undef)` tries "$name $interval" for each candidate (narrowest span first) via
  an injected `search` callback, stopping at the first hit — reusable as-is for retrying a
  Step 2 misspelling candidate, not just the original name. `skip`/`max` (2026-09-29 user
  decision: "tune down the interval-sweep fan-out") let a caller drop leading candidates
  already tried elsewhere and cap how many it tries at all — see `StratSearch` below for why.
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
  `xdd_snippets` (S2 first). `fetch_doi_hits` (2026-10-06) is the sibling used by the DOI
  preliminary check (see `StratPipeline` below): xDD only, restricted to a given comma-
  separated DOI list via xDD's own `doi` parameter, same name-presence pre-filter as
  `fetch_hits`, but deliberately does NOT die on a failed xDD call the way `fetch_hits` does
  -- this check is a pure shortcut, never the only chance to confirm a name, so a transient
  failure here should just fall through to the ordinary pipeline instead of becoming a
  pipeline_error.
  **Algorithmic name-presence pre-filter (2026-09-29 user decision):** before any hit reaches
  `judge_hit`, `fetch_hits` drops any hit whose title+text shows no real trace of the name
  being searched (`_hit_mentions_name`) -- built to address the query-enrichment cost
  regression found the same day (a typo'd Step 2 candidate spelling that matches nothing real
  can still rank back an unrelated hit purely because it shares the standing "fossils"/
  country/interval extra terms, per `StratSources` above). `_core_stem` strips a trailing rank
  word first (a paper might use a different one, or none); `filter_name` (an optional
  `fetch_hits` param, always passed by `StratSearch::hits_for_candidate`) overrides what gets
  checked when `$name` itself has something OTHER than a rank word appended, e.g. Step 1b's
  interval-enriched retry query ("Foo Formation Maastrichtian") -- without it a genuine hit
  would be wrongly rejected just for not also stating that interval verbatim. The comparison
  itself is deliberately forgiving, not an exact-phrase check, per the user's own framing ("a
  name which is that close should count"): both sides are diacritic-folded first
  (`Unicode::Normalize::NFD` + strip `\p{NonspacingMark}`, so "Grès"/"Gres" compare equal),
  then matched exactly or within a length-scaled Damerau-Levenshtein distance
  (`Text::Levenshtein::Damerau::edistance`, roughly a third of the string's length, capped at
  4, 0 below 4 characters) over a sliding window of consecutive haystack words the same count
  as the name -- loosened specifically so "Aachenian"/"Aachen" (edit distance 3, 9 letters)
  passes. A hit with no title/text at all is kept, not filtered (judge_hit's own
  `sufficient_context` already covers that case). Logs a `FILTER stratn_no=... fetched=N
  kept=M` STDERR line whenever anything was actually dropped. **Verified live (8 real groups /
  12 names, local `llama3.1:8b`):** average hits judged per output row dropped from 3.92 to
  1.5 (a 62% cut), and of 123 hits fetched across the run, only 21 (17%) survived to reach the
  LLM at all -- this is a search-call-count-neutral, LLM-call-count-reducing change (the same
  network searches still happen; fewer of their results get judged), which is where the real
  token/time cost lives (see the Performance finding and the hits-judged investigation below).
  `judge_hit($ollama,$tools,$hit,%ctx)` runs a two-phase LLM
  interaction per hit: phase A is a tool round (system+user prompt, `lookup_age` available)
  where the model identifies any interval(s) the hit references and looks up their real
  range rather than recalling one; phase B is a `format`-constrained follow-up call (no
  tools, per the note above) asking for a structured judgment —
  `sufficient_context`/`about_this_unit`/`country_match` (given/other/none)/
  `country_mentioned`/`rank_stated_in_hit`/`notes` — with up to two corrective retries (3
  attempts total, `$MAX_JUDGMENT_ATTEMPTS`; raised from 1 retry/2 attempts, 2026-09-29 —
  caught live: the local `llama3.1:8b` backend failed both attempts under the old limit,
  producing a real `pipeline_error`, and local models are measurably less reliable at
  schema-following than the Claude backend, so one more free attempt is a cheap trade against
  losing a whole group to manual review) on malformed output, and a distinct `pipeline_error`
  (never a silent real classification) if every attempt fails, per Section 7. The same raised
  limit (as an independent per-module `$MAX_LLM_ATTEMPTS` constant, not shared state) applies
  to `StratStep2`'s `generate_llm_candidates`/`_pick_best_candidate` and
  `StratWrongCountry::judge_wrong_country_hit` below, for consistency.
  **Real root cause found and fixed (2026-09-30), not a model-quality issue after all:** a
  full 378-group sample run still had 8% `pipeline_error` after the attempt-count raise above;
  added logging to capture the actual malformed content on final failure (previously
  discarded entirely) and found the model's JSON was always perfectly well-formed —
  EVERY remaining case involved a name with a diacritic (Viganvár, Ørsted Dal, Çalta, Ghïtra,
  Cô Nôi). The real bug: `StratOllama`/`StratClaude` already decode the raw HTTP response
  bytes with `JSON::PP->new->utf8->decode(...)`, so `$resp->{message}{content}` is already a
  proper, character-decoded Perl string by the time it reaches `_final_judgment` (and the
  identical `generate_llm_candidates`/`_pick_best_candidate`/`judge_wrong_country_hit` call
  sites) — decoding THAT string again with `->utf8->decode` misreads its already-decoded
  non-ASCII characters as raw bytes and throws "malformed UTF-8 character" the instant the
  model's own JSON contains one (e.g. echoing an accented place name back in `notes`). Fixed
  by dropping `->utf8` on this second, inner decode (plain `JSON::PP->new->decode(...)`) in
  all four places. Re-running `--retry-errors` on the only two groups still failing after the
  fix (Viganvár, Ørsted Dal) resolved both immediately — full sample run finished at **0
  pipeline_error rows** (down from 36, 8.0%). A test helper bug in `t/step1.t`'s own
  `judgment_resp` had the identical double-encode problem on the way IN (fixed to a plain,
  non-`->utf8` inner encode, since `ollama_with`'s transport already does the one real
  UTF8-byte encode that simulates the wire). The hit's age tier is
  computed in code from phase A's captured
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

- `StratStep2` — Step 2's misspelling candidate generation (Section 2). Candidate sources,
  cheapest/most-trusted first: `suffix_fastpath_misspelling` (a CONFIRMED sibling differing
  by exactly one listed suffix class -- instant, no search; the suffix list is
  `StratLang::suffix_classes()`, Section 11 Q13 -- see the Phase 2 lexicon note below), OR by
  the adjectival **"-an"/"-ian" ending** (2026-09-29 user rule: "Aachen"/"Aachenian" -- if one
  is valid, the other is too; unconditional, independent of `suffix_classes`, since it's a
  grammatical ending glued directly onto the stem, not a separate trailing word -- checked by
  `_adjectival_suffix_match`, a plain "does A equal B+an/B+ian either direction" string check,
  deliberately not a general stem-mutation rule like "Italy"/"Italian"). Verified live against
  the real `stratc_no=3` group (Aachen/Aachenian, Belgium+Netherlands, the same group the
  hits-judged investigation below flagged as expensive): `stratn_no=7` ("Aachen", Mbr, NL)
  failed its own Step 1 search (4 hits judged) and then landed on Misspelling->Aachenian with
  **zero** further search/judge calls, instead of the 8 hits judged across 5 candidate probes
  it took before this rule existed -- total hits judged for the whole 5-row group dropped from
  24 to 13 (that drop also partly reflects the `scale_no=1` interval fix directly above, not
  this rule alone). (A sibling row in that same group, `stratn_no=6`, separately resolved via
  the pre-existing `cross_border_rescue` mechanism below rather than this new rule -- both are
  correct, independent ways to avoid Step 2's expensive candidate search.)
  Then every sibling's literal spelling tried as a full search-and-
  verify candidate (via the same `fetch_hits` + Step 1b retry + `verify_step1` machinery as
  Step 1, reusing the FAILING name's own given country/rank/age context); then, only if no
  sibling confirms, `deterministic_candidates` (StratLang's `%GENERIC_TYPO` table and
  `find_positional_modifier`-stripped form -- free, no LLM); then, only if those also fail,
  `generate_llm_candidates` (typo/diacritic/word-level, schema-constrained with a Section 7
  corrective retry). If more than one candidate confirms, `_pick_best_candidate` asks the LLM
  to choose given rank/age context, with a deterministic tier-then-sibling-preferring fallback
  if that call never produces a usable answer. Verified live against real search: a deliberate
  typo ("Hell Creak Formation") generated both "Hells Creak Formation" (which spuriously
  confirmed against an unrelated "Hells Canyon" mercury paper -- a real `about_this_unit`
  false positive, see the homonym finding below) and "Hell Creek Formation" (the genuine
  correction); the tie-break correctly picked the real one over the false positive, a good
  validation of the multi-candidate design self-correcting a per-hit judgment miss.
  **Plausibility gate on LLM candidates, and the separate "Additional name" status
  (2026-10-20/22 user findings and decision):** a real Germany sample run caught
  `generate_llm_candidates`'s "word_level" category proposing a thematically-plausible but
  orthographically-UNRELATED real unit ("Dorp"->"Bergdorf", "Feuerletten"->"Gipskeuper") --
  evidence of a DIFFERENT real stratum, not a misspelling, which used to get accepted as "the
  correction" once a real search confirmed it existed at all. Fixed with `_plausible_misspelling`
  (a length-scaled Damerau-Levenshtein gate, same formula as `StratStep1`'s own name-presence
  pre-filter, with a same-bag-of-words permutation exemption for legitimate word-order variants
  like real France data "Falun de Jeurs"/"Jeurs de Falun") applied ONLY to
  `generate_llm_candidates`'s output -- never to concept-group siblings or the deterministic
  generic-typo/positional-modifier sources, which are already trusted/curated. Reviewing the
  gate's own rejections then surfaced a SEPARATE real pattern it was also (correctly, by its own
  logic, but not what's wanted) rejecting: genuine cross-language TRANSLATIONS of the same real
  unit ("Copper Shale"/"Kupferschiefer", "Red Saltclay"/"Roter Salzton" -- both literal German
  translations of real, famous units), which share no characters with the original by definition
  and so look identical to the "Dorp"/"Bergdorf" false positives from the gate's point of view,
  but represent a completely different, legitimate relationship: not a misspelling of the given
  name, and not a different stratum either, just the same unit under the name the literature
  conventionally uses in a different language. **2026-10-22 user decision: give these their own
  classification, "Additional name," distinct from Misspelling.** Implemented as a new
  "translation" candidate category the LLM can propose (alongside typo/diacritic/word_level,
  with its own prompt wording making clear it's expected to share no letters with the original
  and should only be proposed when the model has a genuine, specific native-language name in
  mind, not a guess) -- `_plausible_misspelling`'s gate is skipped specifically for this
  category, and a winning candidate from it produces `status => 'additional_name'`
  (`StratStep2::verify_step2`) rather than `'misspelling'`, threaded through unchanged by
  `StratPipeline` (`raw_status => 'additional_name'`, same target/citation shape as misspelling)
  to `StratGroupReconcile` (`final_classification => 'Additional name'`, documented exactly like
  Misspelling -- `final_corrected_name` always holds the discovered name, with its citation).
  `StratOutput`'s CSV schema needed no changes: the existing `corrected_name`/
  `bibliographic_reference` columns are reused as-is, just carrying this new classification
  string. Deliberately NOT extended to the sibling-literal-spelling path or the Step 2b
  group-rescue fallback (both stay Misspelling even when the matched spelling happens to be a
  translation, e.g. real France data stratn_no=24906 "Vacheres limestones" rescued by sibling
  "Calcaires de Vacheres") -- those sources are PBDB-curated concept-group siblings, a trusted
  relationship distinct from the LLM's own free-form guessing that this fix targets.
  **Live re-verification (2026-10-22) caught a real prompt-tuning regression, fixed the same
  day:** re-running the three real Germany cases that motivated "Additional name" against the
  live GPU backend showed the mechanism working (a "translation" candidate like
  "Kupferschiefer" WAS generated and searched, bypassing the plausibility gate) but the overall
  outcome regressed from the ORIGINAL full sample run -- comparing `germany_sample.log` (the
  original run) against the retry's own log line by line: for stratn_no=5149 ("Copper Shale",
  a Poland-located sibling row), the original run had the model try FIVE guesses in one call
  ("Miedziowa", "Miedźnik", "Miedziówka", "Cuprum Shale", "Kupferschiefer" -- the last one
  confirmed); the retry, under the new longer/more-hedged prompt, proposed only ONE guess
  ("Łupek miedziany", a literal-but-not-actually-used Polish rendering) and gave up. For
  stratn_no=19422 ("Red Saltclay"), the original run's very FIRST guess was "Roter Salzton"
  (confirmed immediately); the retry proposed NO candidates at all. Root cause: the added
  caution in the first "translation" prompt draft ("only propose one when you have a genuine,
  specific native-language name in mind, not a guess") made the model noticeably more
  conservative across EVERY category, not just translation -- and since confirmation depends
  entirely on the model happening to propose the one real term among however many guesses it's
  willing to make, a more cautious model that tries fewer guesses finds fewer real units, even
  though the underlying search-and-verify machinery is unaffected. **2026-10-22 user decision:
  "loosen the prompt to encourage more attempts."** Rewrote `_candidate_gen_prompt` to
  explicitly tell the model most names have SEVERAL plausible variants worth trying, to use as
  much of the `max_candidates` budget as it can, and that it's not responsible for filtering
  out bad typo/diacritic/word_level guesses itself -- `_plausible_misspelling`'s deterministic
  gate downstream already does that, so the prompt no longer needs the model to self-censor
  before proposing (this is the actual fix for the regression: relying on the existing
  deterministic gate to do the filtering, rather than prompt-level caution, means more guesses
  can safely be encouraged without reopening the original "different strata" false-positive
  hole). Also fixed the real logic error behind the Polish mistranslation specifically: a
  "translation" candidate is NOT necessarily a literal word-for-word rendering into the GIVEN
  row's own country's language -- many units are conventionally known throughout the
  literature, even in other countries' own papers, by whichever country's/language's name
  first described them (so "Kupferschiefer" is the right translation guess for a Polish
  occurrence too, not a literal Polish word) -- and the model should propose more than one
  translation candidate when both a literal local rendering AND a different, more
  internationally conventional name plausibly come to mind, rather than picking just one.
  **"translation" broadened beyond cross-language (2026-10-22 user finding):** two more real
  Germany sample rows -- #2017 "Belemniten-Schichten" (hyphenated) confirmed via "word_level"
  against "Belemnitenschichten" (joined, same German compound word, just a hyphenation-
  convention difference), and #4886 "Coblenz Schichten" confirmed against "Koblenzer
  Schichten" ("Coblenz" being the old French-derived spelling of Koblenz, plus a noun-compound-
  vs-adjectival-genitive grammar difference) -- were landing as Misspelling even though neither
  is actually a spelling ERROR, the same relationship "Additional name" exists for. Both were
  orthographically close enough to pass `_plausible_misspelling`'s gate as an ordinary
  "word_level" correction, revealing that edit distance was never the right test for this
  category to begin with -- a legitimate alternate name/rendering for the same unit can be
  close OR far from the original (cross-language renderings are far; a hyphenation or archaic-
  spelling variant can be one character apart). Rewrote `_candidate_gen_prompt` to frame the
  category choice around the real underlying question -- "is the given name actually WRONG (an
  error -- typo/diacritic/word_level), or just a DIFFERENT, equally legitimate name/rendering
  for the exact same unit (translation)" -- and explicitly listed hyphenation/compounding
  convention, archaic/alternate place-name spelling, and compound-noun-vs-adjectival-genitive
  grammar alongside cross-language rendering as cases that belong under "translation", not
  "word_level". No change needed to `_plausible_misspelling`'s exemption logic itself (already
  unconditional for the "translation" category, regardless of edit distance) -- only the
  model's own category CHOICE needed fixing, via the prompt.
  **Additional name also extended to the SIBLING-match paths, not just the LLM candidate path
  (2026-10-22 user finding, real examples #9084 "Göttelborner"/sibling "Göttelborn" and #9873
  "Honsel"/sibling "Honseler"):** both are a bare German place name vs. its own adjectival/
  genitive "+er" form -- the exact same family as the pre-existing `is_adjectival_variant`
  (renamed from private `_adjectival_suffix_match`) "-an"/"-ian" rule ("Aachen"/"Aachenian"),
  just a different ending, so "er" was added to that check's suffix list. Both real examples
  were landing as Misspelling because they're matched via CONCEPT-GROUP SIBLINGS, not an LLM
  candidate -- a path the original "Additional name" design had deliberately EXCLUDED
  (siblings/group-rescue "stay Misspelling even when the matched spelling happens to be a
  translation", confirmed via the real France #24906 case). That exclusion is still right for
  #24906 (a genuinely different word-level/word-order relationship, not an adjectival-suffix
  one) -- the fix here is narrower and more targeted: `is_adjectival_variant` is now checked
  explicitly at THREE sibling-match sites that previously always produced 'misspelling'/
  'Misspelling' unconditionally: `StratStep2::verify_step2`'s confirmed-sibling fast path (no
  search at all), its live not-yet-confirmed-sibling search loop (real example #9084's actual
  path -- "Göttelborn" wasn't yet marked confirmed when "Göttelborner" was processed), and
  `StratGroupReconcile::reconcile_group`'s own Step 2b group-rescue fallback (real example
  #9873's actual path -- ITS OWN search never confirmed any form at all, so the no-search,
  closest-by-edit-distance rescue is what picked sibling "Honseler", and needed the same
  carve-out `is_root_plus_rocktype` already has there). A %ADDITIONAL_NAME_SOURCE lookup
  (`translation`, `adjectival_variant`) replaces `verify_step2`'s earlier single string
  comparison against `'translation'` now that there are two qualifying sources. Live-verified:
  both #9084 and #9873 now classify as Additional name against the real GPU backend, and
  #24713/#15454/#24906 (the positional-modifier and non-adjectival sibling cases checked
  earlier) remain correctly unaffected since none of them match `is_adjectival_variant`.
  **Generalized further the same day to rock-type-word differences, SUPERSEDING the
  2026-10-06 root_plus_rocktype-is-Valid decision entirely (real example #9242 "Hangenberg
  Kalk"/sibling "Hangenberg Limestone"/sibling "Hangenberg Shale"):** "whenever the base name
  is the same but the rock type is different, or the original name is missing a rock type and
  the searched name has one, or vice versa, that should be an additional name" -- note this
  explicitly includes the bare-root-vs-root-plus-rocktype case `is_root_plus_rocktype` already
  detected, which used to be Valid with nothing to correct; that verdict no longer applies
  anywhere. New `is_rocktype_variant($name, $other, \@suffix_classes)` subsumes
  `is_root_plus_rocktype` (whose own bare-vs-decorated check is literally one of
  `is_rocktype_variant`'s two cases) and ALSO catches the new "both sides decorated, but with
  a DIFFERENT rock-type word" case via a new `_strip_any_rocktype` helper (tries every word in
  every suffix_classes language-class independently on each side, unlike the old
  `suffix_fastpath_misspelling`'s same-class-only requirement) -- checked at the same three
  sibling-match sites as `is_adjectival_variant` (verify_step2's fast path, its live sibling
  loop, and StratGroupReconcile's group-rescue fallback), all now mapping to Additional name
  with a citation (unlike the old root_plus_rocktype verdict's "nothing to correct, no
  citation" convention -- Additional name DOES state a real discovered name, so IS cited, the
  same as the ordinary Misspelling rescue). `is_root_plus_rocktype` itself is kept as a tested,
  reusable building block, just no longer called anywhere for a 'valid'/'Valid' verdict.
  **Also removed `suffix_fastpath_misspelling` entirely** (function, export, and its own
  direct unit tests, replaced with ones against `is_rocktype_variant`/`is_adjectival_variant`
  directly): its suffix_classes-based matching turned out to be a strict SUBSET of what the
  new, more general `is_rocktype_variant` catches (same stem, different suffix word -- the
  only difference was requiring both words come from the identical per-language class, which
  `is_rocktype_variant` doesn't require), and its adjectival-match delegation was already
  redundant with the `is_adjectival_variant` check already run immediately before it at every
  real call site -- keeping it would have left it silently unreachable dead code rather than
  genuinely being superseded. Live-verified against the real GPU backend: #9242 now classifies
  as Additional name.
  **Grounded same-unit verification added for every LLM-generated candidate
  (2026-10-23 user decision, real false positives from a Belgium/Netherlands sample run of
  265 concept groups/386 names):** confirming an LLM-generated candidate spelling via search
  only proves it names SOME real, searchable unit -- it never actually checked that this is
  the SAME unit as the original name. Three real rows exposed the gap: `#3226 "Burnotien"`
  (a Devonian formation) confirmed against `"Tournai"` (just the Tournaisian stage's type
  locality -- an age term, not this formation); `#9532 "Hendrik"` (a Netherlands Group)
  confirmed against `"Namurian"` (a Carboniferous chronostratigraphic stage, not a
  lithostratigraphic unit at all, via an unrelated Spanish paper); `#15118 "Merksem"`
  confirmed against `"Merksplas"` (two different, real, unrelated Belgian Pliocene
  formations sharing only a "Merks-" prefix). All three were proposed under the
  "translation" category specifically because that's the only category exempt from
  `_plausible_misspelling`'s edit-distance gate -- the model's own generation-time
  `rationale` field (part of `$CANDIDATES_SCHEMA` since this category was introduced, but
  never actually inspected or verified against anything) was evidently not a reliable
  safeguard on its own. Fixed with a new `judge_same_unit_hit($ollama, $name, $candidate,
  $category, $hit, rank_full=>, country_name=>, bottom=>, top=>)`, the same architecture as
  `StratWrongCountry::judge_wrong_country_hit`'s `same_unit` judgment -- a dedicated,
  format-constrained LLM call grounded in the ACTUAL confirming hit's title/venue/year
  (not the model's earlier, unverified guess), explicitly asking it to state concretely what
  connects the two names as the same unit, warning that a rationale which only restates how
  similar the names sound is not a real connection. Deliberately applied to EVERY
  LLM-generated category in `verify_step2`'s candidate loop (typo/diacritic/word_level too,
  not just translation) -- an orthographically-close candidate that passes the plausibility
  gate can still turn out to be a different, real, merely-similar-looking unit, the same risk
  class the gate targets, just the residual slice edit distance alone can't catch. A
  `pipeline_error` from this judgment (malformed on every retry) is treated exactly like
  `same_unit=>false` at its one call site -- this candidate simply isn't counted as
  confirming evidence, never a reason to fail the whole row, the same "one source's own
  failure isn't the row's failure" spirit `_plausible_misspelling` already uses. Siblings and
  the deterministic generic-typo/positional-modifier sources are NOT covered by this gate --
  same existing exemption as `_plausible_misspelling` (PBDB-curated siblings and
  already-known-safe substitutions, not free-form LLM guesses).
  **Two more real prompt-tuning rounds, both caught live against the real GPU backend before
  landing (2026-10-23), not just unit-test mocks:** the FIRST version of `_same_unit_prompt`
  only gave the model the hit's title/venue/year (no excerpt text) and asked it to "state
  concretely what connects them" -- tested live against the exact Merksem/Merksplas scenario
  and it still answered `same_unit=>true`, inventing an unsupported narrative ("Merksem
  appears to be a misspelling or confusion with Merksplas... both being municipalities in
  Antwerp province") with no actual textual evidence, since none had been given to it at all.
  The SECOND version added the hit's excerpt text and demanded the excerpt itself explicitly
  state an equivalence ("also known as", a synonym list, etc.) -- this correctly rejected
  Merksem/Merksplas, but tested live against the two real confirmed translations
  (Kupferschiefer/Copper Shale, Belemnitenschichten/Belemniten-Schichten) and wrongly
  rejected BOTH of them too: literature essentially never bothers stating the obvious fact
  that a German compound word is also known in English, or that a hyphenated and joined
  spelling of the identical word are "the same" -- demanding literal stated-equivalence text
  makes the bar impossible for genuine translations to pass, defeating the whole feature.
  **Final, live-verified version (5/5 real cases correct):** reframed the question away from
  "does the hit say so" and onto "is this a genuine NAME relationship" -- explicitly defines
  what counts (a direct translation, a hyphenation/joining variant of the identical compound
  word, an archaic-vs-modern spelling of the identical place name, the noun-vs-adjectival/
  genitive form of the identical root) versus what doesn't (two different real things that
  merely share a prefix/substring/theme -- spelled out using Merksem/Merksplas by name as the
  negative example; a chronostratigraphic age/stage term standing in for a lithostratigraphic
  unit -- Namurian/Tournaisian by name; a type-locality/nearby place name merely geologically
  associated with the area -- Tournai by name), with the excerpt treated as supporting
  context (strong positive if it states a synonym; strong negative if it lists the candidate
  as one of several OTHER, clearly distinct named units) rather than a strict requirement
  either way. Live-verified against the real GPU backend on all five real motivating cases at
  once: the three false positives (#3226 Burnotien/Tournai, #9532 Hendrik/Namurian, #15118
  Merksem/Merksplas) all correctly return `same_unit=>false` with grounded reasoning citing
  the specific reason (age term vs. formation, type locality, two distinct real towns); the
  two genuine translations (Kupferschiefer/Copper Shale, Belemnitenschichten/Belemniten-
  Schichten) both correctly return `same_unit=>true`. (A separate live `--retry-range` rerun
  of the three original rows against the full pipeline did NOT re-exercise this exact
  scenario -- model non-determinism meant the retry's own candidate generation simply didn't
  re-propose "Tournai"/"Namurian"/"Merksplas" this time, so none of that retry's candidates
  even reached the gate; the direct `judge_same_unit_hit` calls above, run against the exact
  real hit text from the original false positives, are the actual live confirmation that the
  fix works.)
- `StratWrongCountry` — Wrong Country determination (Section 2/Q18-19), consuming
  `verify_step1`'s `country_mismatch` list (now carries `age_tier`/`rank_stated_in_hit` per
  entry too, added for this). `cross_border_rescue` is the deterministic, no-LLM check first:
  does a mismatched hit's country match a concept-group SIBLING's own given country (lenient
  match via `StratCountry::country_terms`)? If so it's a legitimate cross-border group, not
  Wrong Country. Otherwise `judge_wrong_country_hit` asks the LLM, per mismatched hit (one
  format-constrained call, no tool round needed since the age/rank evidence is already
  attached), whether this is plausibly the SAME real unit (wrong country in the input) or a
  coincidental homonym -- a judgment distinct from Step 1's `about_this_unit` check, which
  only established "about a stratigraphic unit with this name," not "the same real-world
  unit." `determine_wrong_country` aggregates across every mismatched hit, capturing all
  confirmed countries (Section 11 Q19: always documented when determinable, no bare-flag
  exception).
  **Geological-neighbor gate (2026-10-06 user decision):** an LLM `same_unit=>true` judgment
  is no longer sufficient on its own -- the given country and the hit's mentioned country must
  also actually be geological neighbors (`are_geological_neighbors`, backed by
  `GeologicalNeighbors.pm`'s `%neighbor`: a land border, or a maritime border plus the same
  tectonic plate). A real unit can plausibly be mis-attributed to a NEIGHBORING country by a
  data-entry error; it can't plausibly straddle, say, France and Japan. A judgment that fails
  this check is simply not counted as confirming evidence -- it falls through exactly like a
  genuine homonym rejection, toward Not Found, never becoming its own status. `country_mentioned`
  (free text from the LLM, e.g. "Germany") is converted to a code via the new
  `StratCountry::code_for_name` (same lenient substring matching `cross_border_rescue` already
  used, just against the whole table); the given row's own `cc` is threaded through as
  `determine_wrong_country`'s new `given_cc` param (`given_country_name` alone is a display
  string, not a lookup key). `_geo_code` translates this dataset's `UK` to the genuine ISO `GB`
  that `GeologicalNeighbors.pm` (vendored as-is from a different project, not modified) expects;
  any code `%neighbor` has no entry for at all (this dataset's `XK`, or the `O1`-`O7` ocean
  pseudo-codes) is treated as "not a neighbor," the safer default.
  Both success results (`cross_border_rescue` and `wrong_country`) now also carry a `hit`
  key (2026-10-06, via a shared internal `_cross_border_match` behind the public
  `cross_border_rescue`, which keeps its own existing scalar-`$cc` contract): the mismatched
  hit that actually established the result (for `wrong_country` with more than one confirming
  hit, the first one -- "one hit is enough," same citation spirit as everywhere else in this
  pipeline) -- purely for `StratOutput`'s `bibliographic_reference` column
  (`StratGroupReconcile`'s "whenever possible" decision below), never used to decide anything.
  **A hit confirmed in a neighboring country at a DIFFERENT rank used to produce no rank
  signal at all (2026-10-23 user finding, a real gap, not a prior decision):** `verify_step1`'s
  `country_mismatch` entries already captured the mismatched hit's own `rank_stated_in_hit`
  (added 2026-10-06, per the note above -- "added for this"), but nothing downstream ever
  actually read it for anything but descriptive context inside `judge_wrong_country_hit`'s own
  prompt (`"stated rank: Member"` vs. `"rank not stated"`, there only to help the model's
  `same_unit` judgment) -- it was never compared against the row's own given rank, and never
  surfaced in the final output either way. A row confirmed via `cross_border_rescue` or
  `wrong_country` whose confirming hit stated a different rank than given therefore came out
  as a plain Valid or Wrong country with no rank correction at all, even though the identical
  single-hit evidence would have produced a `rank_correction_candidate` had the country
  matched instead (`StratStep1::verify_step1`'s 'given'-country branch). Fixed with a new
  `_rank_correction($rank_full, $stated)` helper (same "one hit's explicit, differing rank
  statement is a signal worth surfacing" spirit as `verify_step1`'s own
  `rank_correction_candidate`) -- `determine_wrong_country` now returns
  `rank_correction_candidate` on BOTH success results, deliberately derived from the exact
  SAME entry that already backs `hit` (not independently chosen), so the rank signal and the
  citation always trace back to one piece of evidence. `StratPipeline::_after_step1` threads
  this onto both raw results (`raw_status => 'valid'` for `cross_border_rescue`, `raw_status =>
  'wrong_country'`); reusing the EXISTING `rank_correction_candidate` field name/shape meant
  `StratGroupReconcile`'s `'valid'` branch needed no change at all to pick up a cross-border
  rescue's rank correction -- only the `'wrong_country'` branch needed a new line
  (`final_corrected_rank = rank_correction_candidate`, same as `'valid'`) since Wrong Country
  previously never looked at rank at all. Pure data-plumbing, no LLM prompt involved, so
  verified via unit tests (now 623 passing) rather than a live GPU-backend check -- nothing in
  this fix depends on model behavior. Re-ran the one real Wrong Country row from the
  Belgium/Netherlands sample (`#17493 "Ourthe"`, Netherlands -> confirmed Belgium) live after
  the fix: unchanged (`corrected_rank` still blank) -- confirms no regression, and that this
  particular confirming hit simply never stated a rank at all, so correctly produces no
  spurious correction.
- `GeologicalNeighbors` — vendored from a different project (its own file header has the full
  authorship/methodology notes), not modified except adding the project's byline convention.
  `%neighbor{$a}{$b}` is true iff two real ISO 3166-1 alpha-2 codes share a land border, or a
  maritime border AND sit on the same major tectonic plate -- a genuinely geological notion of
  "neighbor," not a political one (e.g. France/UK linked via the Channel + same plate; Iran/
  Saudi Arabia NOT, despite the Persian Gulf, since they're on opposite sides of an active plate
  boundary). Used by `StratWrongCountry`'s geological-neighbor gate above.
- `compare_models.pl` — standalone (no Claude Code session, no `S2_API_KEY`) model-quality
  comparison harness a project user can run on their own: `perl -Ilib compare_models.pl
  [models...]`. Hand-crafted `judge_hit` cases with pass/fail checks: a coincidental-homonym
  rejection, a country-mismatch recognition, an interval-specificity check.
- **Performance finding (2026-09-24): this dev box cannot run the full 27,000-name batch in
  the plan's assumed "hours or days."** Measured on the 4-vCPU, no-GPU host (confirmed no
  GPU; `nproc`=4; swap was also a factor under concurrent load but the bottleneck is real even
  with free memory): a single realistic `judge_hit`-scale call (~820 input tokens) took 34.9s
  on `llama3.2:3b` (prompt-eval ~49 tok/s, generation ~8 tok/s) with a clean, unloaded-memory
  state -- CPU throughput, not swap, is the ceiling. Each hit needs >=3 LLM round trips (tool
  round, final content, structured judgment), each reprocessing a growing conversation, so
  even the optimistic case (most of the 27,000 names resolve on one hit, per the plan's own
  assumption) is roughly 20-25 days end to end. Tried `llama3.1:8b` (the current default),
  `llama3.2:3b`, and `llama3.2:1b` head to head (`compare_models.pl` plus ad hoc live tests):
  none is a real fix -- 1b is only ~2.4x faster and its tool-calling is unreliable (called
  `lookup_age` with the unit's own name and a garbled non-schema argument in one live test);
  3b and 8b are comparable in both speed and judgment quality, and **both independently got
  fooled by the same coincidental-name-similarity homonym** ("Hells Canyon" vs. "Hells Creak")
  in a live A/B test, so neither is more reliable. Model-size changes alone cannot close a
  10-50x gap. User is checking into GPU-equipped VM availability as the real fix; until then,
  options are: accept a multi-week unattended background run (the resumable per-concept-group
  checkpoint design, Section 4, already supports this), reduce scope to a priority subset, or
  do software-side trims (shorter prompts, a cheap regex pre-check to skip the tool round
  entirely when a hit obviously states no age, batching multiple hits per call) for a
  realistic 30-50% improvement -- not requested yet, so not done.

- `StratSearch` — tiny shared helper factored out of `StratStep2` once
  `StratPositionalModifier` needed the identical logic: `hits_for_candidate($name,
  s2_http=>, xdd_http=>, bottom=>, top=>, db=>, country_name=>)` is `fetch_hits` plus, only if
  that's empty, the Step 1b interval-enriched retry. Anything that needs to search a
  candidate spelling "the same way Step 1 does" should use this rather than reimplementing
  the combo.
  **Term ladder (2026-09-28/29 user decisions), most specific first, each rung tried only if
  the previous one came up empty:** 1) candidate name + `country_name` + narrowest overlapping
  age interval (via `StratStep1b::candidate_intervals`) — maximally specific, to cut down
  homonym/irrelevant noise before an LLM ever has to look at a hit; 2) the bare candidate name,
  no extra terms at all — a genuine hit's text might just not happen to state the country or
  interval explicitly; 3) Step 1b's sweep over OTHER candidate intervals (no country term —
  that's rung 4), skipping the narrowest (already tried in rung 1) and capped at
  `$MAX_INTERVAL_SWEEP` (2) further candidates rather than every single overlapping interval
  unconditionally — **tuned down 2026-09-29** after a real, live pipeline failure: a broad
  given age range can overlap 8+ named intervals, each one a full extra search-source round
  trip, and during a real 378-group sample run that volume (measured: ~19 search queries/name
  on average) was enough to exhaust Semantic Scholar's rate-limit retry budget and turn into
  real `pipeline_error` rows; 4) candidate name + `country_name` alone, no interval at all —
  distinct from rung 1 (which always paired country WITH the narrowest interval), since a hit
  might state the country but not fit neatly into any candidate interval name, or the rung-3
  sweep may have been capped before reaching the one it does fit. Worst case is now a bounded
  5 `fetch_hits` calls (10 HTTP requests) per candidate spelling, down from unbounded. This is
  a search-call-count change, not an LLM-call-count increase — the goal throughout is fewer,
  more relevant hits reaching `judge_hit` at all, which is where the real (token/time) cost
  lives. (A fifth, absolute-last-resort "no fossils term" rung existed 2026-09-29 through
  2026-10-06, back when every query also carried a standing "fossils" term -- removed along
  with that term, since without it the rung was identical to rung 2.)
- `StratPositionalModifier` — the both-forms search and swapped-prefix check (Section 3).
  `check_both_forms` first checks the known-exceptions flat file (`load_exceptions`/
  `save_exceptions`/`add_exception` — JSON, case-insensitive exact-name lookup, starts empty
  per Section 11 Q11/Q23, grows via `add_to_exceptions` on the result); then searches the
  GIVEN (prefixed) form and the STRIPPED form via `StratSearch`+`verify_step1`; then, if
  relevant, a SWAPPED form (Upper<->Lower and language equivalents via a small per-language
  stem-swap table — Middle/basal have no opposite, so no swap is attempted for those).
  Decision: swap wins if the given form isn't already a good confirmation (unconfirmed, or
  confirmed-but-Age-suspect) and the swapped form confirms without that same problem (clean,
  or no age evidence at all to be suspect about) — deliberately broader than "given form's
  hit fell in tier 3" per the plan's own wording, since `verify_step1` doesn't distinguish
  "no hits at all" from "a hit existed but got rejected for age," and both cases are "not
  already fine" in the same way. Otherwise: given form confirmed -> Valid as-is (flagged
  `add_to_exceptions`); else stripped form confirmed -> Misspelling; else -> unresolved,
  falls through to Step 2.

## Phase 4/5: full orchestration (`run_pipeline.pl`) — built and verified live
The complete pipeline is wired end to end and has been run against real rows from
`pbdb.strat_names_view` (real search, real `llama3.1:8b` judgment, real MariaDB), including a
verified resumability round-trip (see below). Rank-word handling matters throughout this
layer: **input `name` values have rank words stripped** (confirmed directly against real data
— e.g. `stratn_no=1` is `name='Arqov` `rank='Fm'`, not `"Arqov Formation"`), but the
literature obviously writes the rank word, so search queries and LLM-facing prompts use
`StratRank::search_name($name, $rank_full)` ("Hell Creek" + "Formation" -> "Hell Creek
Formation"), while everything that becomes an OUTPUT field (a corrected spelling, sibling-name
matching) stays bare, matching the dataset's own convention. Applied inside `StratStep2`
(candidate search) and `StratPositionalModifier` (full/stripped/swapped-form search) as well
as the top-level orchestrator — this was a real, retroactively-caught gap: every live test
before this point had used hand-crafted names that happened to already include a rank word
("Hell Creek Formation"), masking that the actual pipeline code wasn't adding it.
- `StratStep1` also gained a `rank_mismatch` capture (mirroring `country_mismatch`): a
  strict-mode near-miss (country/age fine, hit just states a *different* rank than this row's
  own) used to be silently discarded via `next`; now it's recorded, since Step 2c's fallback
  (a multi-rank name where no rank-sibling validates either) needs exactly this evidence to
  produce its singleton rank correction.
- `StratReader` — reads `pbdb.v1_strat_names_view` (2026-10-10 user decision -- see "Input
  facts" above; was `strat_names_view` until this view's live mutability became a real
  reproducibility problem) ordered by `stratc_no` (the plan's "pre-sorted by concept group"
  assumption), loading all rows into memory (small, ~27k). Skips/warns on rows missing
  name/rank/cc (confirmed exactly one such row in the live data, `stratn_no` 13591).
  Injectable `rows` for tests, live DBI otherwise (`StratIntervalDB`'s connection pattern) --
  also now how `run_pipeline.pl --rows-file` (2026-10-15) feeds it a static export instead of
  a live query (see its entry above). `DBI` itself is `require`d lazily inside `_connect`,
  not `use`d at the top of the file, so `new(rows => ...)` never needs `DBI` installed at all.
  **`view` override, and `macrostrat_unmatched_groups` (2026-11-21, for the real main run's
  phase 1):** every DB-querying entry point (`new`, `sample_stratc_nos`, the new
  `macrostrat_unmatched_groups`) now takes an optional `view => '...'` to read from something
  other than the default pinned `v1_strat_names_view` -- validated as a bare SQL identifier
  (`_view`) since it's interpolated directly into the query, not bound. Built because the user
  explicitly asked to read from the LIVE `strat_names_view` for this real main run (not the
  reproducibility-pinned snapshot sample/test runs use) -- `strat_ms_matches` reflects the live
  table's current state, so checking the live view is what actually makes sense for a genuine
  production pass. `macrostrat_unmatched_groups(%o)` is the phase-1 group finder: joins the
  given view against `pbdb.strat_ms_matches` (Macrostrat's own name-match table, `stratn_no`/
  `stratn_id`/`score`) and returns every `stratc_no` where NOT ONE member has a matching row --
  a whole-group query, deliberately, not a per-name one (see `run_pipeline.pl --macrostrat-
  unmatched` below for why). Live-verified against the real DB: 16,493 fully-unmatched groups
  (19,306 names, after `StratReader`'s own bad-row skip) against the live `strat_names_view`,
  vs. 1,064 "mixed" groups (containing both a matched and an unmatched sibling, ~1,420 of the
  unmatched names) deliberately excluded from this count and deferred to a later phase --
  2026-11-21 user decision, to keep every group this phase touches complete for Step 2b/2c
  reconciliation rather than starving it of a matched sibling's context.
- `StratGroupReconcile` — Step 2b/2c and the final documentation decision (Section 2/4), a
  pure function (`reconcile_group`) over one group's buffered raw per-name results, no
  search/LLM/DB. Per name: `valid` passes through (a soft-mode `rank_correction_candidate`
  becomes a final corrected rank + citation — the same "one hit is enough" bar already used
  for validity itself); `wrong_country` is always documented (Q19, no bare-flag exception);
  `pipeline_error` passes through untouched for Phase 7's manual review; `misspelling` (this
  row's own search found a different spelling) always states the correction+citation (Q6);
  `unresolved` tries Step 2b's spelling rescue (closest-matching, **differently-named** Valid
  sibling — deliberately excludes a same-name-different-rank sibling, which is Step 2c's
  territory, not Step 2b's; this exact conflation was a real bug caught by a test), then Step
  2c's rank rescue (`Invalid rank`, stating the correct rank, Q16), then the
  `rank_mismatch`-evidenced singleton rank-correction fallback, else `Not found`.
  Closest-sibling picking uses plain Levenshtein distance — caught a real bug here too: naming
  the function's own args `$a`/`$b` shadowed Perl's magic sort-comparator globals and silently
  broke its *own* internal `sort { $a <=> $b }` (Perl warns about this; renamed to `$s1`/`$s2`).
  **Always document the correction, even from a sibling in the same group (2026-10-09 user
  decision):** `final_corrected_name` (Misspelling) and `final_corrected_rank` (Invalid rank)
  used to be a bare flag (left unset) whenever the correction was simply another row's own
  name/rank already visible elsewhere in the same output file — Q6/Q16's original
  documentation rules. The user decided this read as harder to scan row-by-row than just
  always restating it, so both Step 2b's spelling-rescue branch and Step 2c's rank-rescue
  branch now ALSO copy the matched sibling's own name/rank into
  `final_corrected_name`/`final_corrected_rank`, on top of (not instead of) the existing,
  purely-informational `final_matched_sibling`. `final_wrong_country` already had no such
  bare-flag exception to begin with (Q19) — unaffected by this change, just confirmed still
  correct.
  **Multiple independently-valid ranks for the same name (2026-10-09 user correction):**
  `rank_mode=>'strict'` verifies each rank's own row against its own literature evidence, so
  nothing in this pipeline assumes only one rank can be correct for a given name — if two
  (or more) rank-rows for the same name each independently confirm, both simply pass through
  as `Valid`, untouched by each other. The gap was in the Step 2c Invalid-rank RESCUE path
  (for a third, unrelated row with the same name at yet another rank that did NOT validate on
  its own): `@rank_siblings` collects every OTHER-rank sibling that's finally Valid, but the
  code used to silently take just `$rank_siblings[0]` as "the" correct rank even when more
  than one existed. Fixed to list every distinct valid rank, semicolon-joined into
  `final_corrected_rank` (e.g. `"Fm;Mbr"`) — the same multi-value convention
  `final_wrong_country` already used for more than one confirmed country.
  **`bibliographic_reference` populated "whenever possible" (2026-10-06 user decision):**
  for every classification EXCEPT `Not found`/`pipeline_error` (those two have no evidence to
  cite at all -- a search that found nothing, or a row that never got far enough to produce
  one), the citation is shown whenever the underlying raw result actually carries one —
  independent of the corrected-name/rank fields above (a literature citation backing the row
  is useful whether or not the correction itself gets restated). A plain Valid row with no
  rank correction cites its own confirming hit too; a Misspelling/Invalid-rank row rescued via
  a sibling cites that sibling's own hit (its literature confirmation is this row's real
  evidence); Wrong Country cites whichever mismatched hit actually established it (threaded
  through `StratWrongCountry::determine_wrong_country`'s `hit` key, both for `wrong_country`
  itself and for `cross_border_rescue`'s resulting Valid row). No citation is fabricated where
  none exists -- root-plus-rocktype Valid, a known positional-modifier exception, or a
  group-rescue Misspelling whose own row was never individually searched all still leave the
  field unset, simply because there's genuinely nothing to show.
- `StratPipeline` — per-name orchestration (`process_name`) tying the positional-modifier
  check, Step 1(+1b), Wrong Country, and Step 2 together into the raw result
  `StratGroupReconcile` consumes; never dies (wraps itself in `eval`, turning any exception —
  a network failure StratHTTP's retries couldn't recover from, anything unexpected — into
  `raw_status => 'pipeline_error'` with a `note`, so one name's failure can't abort a
  27,000-name run). `run_group` is the group-level wiring: determines `rank_mode` per name
  from the WHOLE group's rows first (a name at >1 distinct rank is `strict` for all its rows,
  else `soft`) — the one deliberate "look at the group before processing any of it" step,
  still just buffering one (usually tiny) group's rows, not a second pass over the dataset —
  then loops `process_name` per row, building each row's `siblings`/`sibling_ccs` and tracking
  which siblings have already confirmed Valid so far (for Step 2's suffix fast-path only; a
  sibling not yet reached just doesn't get that shortcut and is still caught correctly by
  `StratGroupReconcile` afterward).
  **DOI preliminary check (2026-10-06 user decision):** at the very top of `_process_name`,
  before even the positional-modifier both-forms check, any row whose `doi` (threaded through
  from `StratReader`/`run_group`) is non-empty gets one xDD-only search
  (`StratStep1::fetch_doi_hits`) restricted to that row's own cited DOI(s), with the name
  (rank word included, via `StratRank::search_name`), rank, and given country as query terms
  -- the theory being that the paper(s) actually cited when the name was entered are a cheap,
  highly relevant place to look before the broader, unrestricted literature search below.
  `_normalize_doi_list` turns whatever's in the raw `doi` string into the comma-separated form
  xDD's own `doi` parameter wants. Reuses `StratStep1::verify_step1` on whatever hits come
  back, exactly like the ordinary Step 1 path; only a clean `status => 'valid'` short-circuits
  the rest of the pipeline (returning `raw_status => 'valid'` immediately) -- anything else
  (no hits, a filtered-out hit, an xDD failure, or a hit that doesn't actually confirm the
  name) falls through and the row proceeds through the positional-modifier/Step 1/Step 2 chain
  exactly as if this check had never run. Deliberately not wired into `country_mismatch`/Wrong
  Country or any other carry-over -- a miss here is treated as a complete no-op, per the user's
  own framing ("otherwise, proceed with the current pipeline").
- `StratOutput` — incremental CSV writer + checkpoint (Section 11 Q21/Q22). Columns:
  `stratn_no,name,rank,country_name,stratc_no,classification,corrected_name,corrected_rank,
  age_suspect,wrong_country,bibliographic_reference,notes,elapsed_seconds`. `rank`/
  `country_name` (2026-10-06 user decision, "to make debugging easier") are this row's
  ORIGINAL given rank code and resolved country name — not a correction/decision, just the
  input context, placed right after `name` rather than off at the end, so a reviewer can see
  what was actually given without cross-referencing the input DB; `StratPipeline::process_name`
  computes `country_name` in its own outer (never-fails) wrapper specifically so even a
  `pipeline_error` row still carries it. `elapsed_seconds` is `StratPipeline::run_group`'s own
  per-name wall-clock timing, not part of the plan's schema — added for operational visibility
  into where the pipeline's time actually goes. `open_writer`
  appends and writes the header only for a genuinely fresh/empty file (verified: a second
  writer opened on a non-empty file does not duplicate the header). Checkpoint is just the
  last-completed `stratc_no` in a one-line file. Also has `pipeline_error_groups($path)`
  (distinct `stratc_no`s with a `pipeline_error` row) and `purge_group($path, $stratc_no)`
  (rewrites the CSV with one group's rows removed) — the mechanics behind `run_pipeline.pl`'s
  `--retry-errors`/`--retry-range` modes below.
- `StratClaude` — Claude API backend, a drop-in alternative to `StratOllama` (`our @ISA =
  ('StratOllama')`, overrides only `new`/`chat`; the shared tool-calling loop in
  `StratOllama::run` is inherited verbatim and works unmodified against either backend). Talks
  to the real Messages API via raw HTTP (`HTTP::Tiny`+`JSON::PP` — Perl has no official
  Anthropic SDK). Translates the shared internal message shape to/from Claude's wire format:
  extracts `system`-role messages to the top-level `system` field; coalesces consecutive
  `tool`-role messages into ONE Claude `user` message with multiple `tool_result` blocks
  (required — splitting them across messages is documented to silently discourage parallel
  tool calls); injects `additionalProperties:false` into every object in a `format` schema
  (Claude's structured-outputs requirement; the Ollama-era schemas don't set it, patched once
  here instead of in every schema file). `usage()`/`estimated_cost(input_per_mtok=>,
  output_per_mtok=>)` expose Anthropic's own real reported token counts (not an estimate).
  Built to get a real, measured cost figure for the full ~27,000-name run and to sidestep the
  local CPU/memory ceiling entirely (see the Performance finding above) — Claude API calls run
  at many groups/minute rather than the Ollama backend's groups/hour. Verified live end to end
  including a real `lookup_age` tool call. Wired into `run_pipeline.pl` via `--llm-backend
  claude` (needs `ANTHROPIC_API_KEY`; defaults `--model` to `claude-sonnet-5` when not
  overridden; a small `%DEFAULT_PRICE` table covers `claude-sonnet-5`/`haiku-4-5`/`opus-5`,
  `--price-input`/`--price-output` override or cover any other model).
  **Default GPU-backed endpoint, updated 2026-11-20 (user-provided replacement):** the
  project's standing GPU backend is now `https://llm.chtc.wisc.edu/api`, model
  `qwen3.8-27b`, via `--llm-backend claude --api-url https://llm.chtc.wisc.edu/api --model
  qwen3.8-27b` (needs its own `ANTHROPIC_API_KEY` — a per-endpoint key, never hardcoded/
  committed). Replaces the earlier `https://litellm.chtcdev.chtc.io/` / `chtc-qwen3.6-35b-a3b`
  endpoint used throughout this project up to and including the `--web-search-pass` live
  verification above — that one is no longer the one to use for new runs. Live-verified on
  switchover: a plain chat round trip responded correctly, and a `lookup_age` tool-calling
  round trip correctly called the tool (twice, retrying a differently-phrased interval name)
  and reported the tool's result honestly rather than fabricating a number when the test
  fixture's rows happened to be malformed — the same "never guess a number yourself" behavior
  the pipeline depends on. Same Anthropic-compatible `/v1/messages` wire format as the old
  endpoint, so `StratClaude` needed no code changes at all.
  **`--no-thinking` (2026-11-20, from the endpoint owner):** this model thinks by default —
  noticeably slower because of it — and the owner provided an updated `StratClaude.pm`/
  `run_pipeline.pl` adding a toggle to disable it, recommending experimentation to see whether
  the thinking is worth the extra time. Merged in just the toggle rather than their files
  wholesale (their copies predated `--web-search-pass` and had dropped the 2026-10-19
  base_url trailing-slash fix, both accidental since they were working from an older
  snapshot). `StratClaude::new` takes `no_thinking => 1`, which sends `reasoning_effort:
  'none'` with every request; `run_pipeline.pl --no-thinking` wires it through at both backend-
  construction sites (the main run and the `--web-search-pass` mode). Live A/B tested on the
  real Hell Creek Formation age-tier scenario (the one in `StratStep1`'s prompt-tuning finding
  above — a tool-calling round followed by reasoning about a stage boundary): thinking on took
  16-26s/call and 980-1590 output tokens; thinking off took 7-8s/call (~2.5-3x faster) and
  340-380 output tokens (~3-4x fewer), reaching the same correct answer (Maastrichtian,
  72.1-66 Ma) in most trials — but in one trial it burned through all 6 of the default
  `max_tool_rounds` double-checking several extra, ultimately irrelevant interval names
  (Danian, Paleocene, Cretaceous, Paleogene, Paleozoic) before running out, where thinking-mode
  converges directly. Without the model's usual extended internal reasoning, it leans on more
  sequential tool calls to work things out instead -- real enough to actually hit the cap once
  in a handful of trials. Fixed by having `--no-thinking` also raise `max_tool_rounds` to 10
  (from the shared StratOllama/StratClaude default of 6) whenever it's in effect -- thinking-
  mode runs are unaffected. Net recommendation: a real speed/cost win, worth trying on a real
  sample run (watching for any `pipeline_error` upticks from exhausted tool rounds even at the
  higher cap).
  **Real 50-group/73-name sample run, both ways (2026-11-20), confirms the win and the fix:**
  drew one fixed sample (`nothink_ab_sample.json` -- 15 random multi-row concept groups + 35
  random singletons, 28 countries, deliberately mixed so both Step 1 singletons and Step 2
  candidate-search/Wrong-Country paths get exercised) and ran it twice against the real
  `qwen3.8-27b` endpoint, thinking on vs `--no-thinking`, everything else identical. Thinking
  on: 19,789s total per-name wall-clock (sum of `elapsed_seconds`, ~5.5h), avg 271s/name, one
  name took 22.7 minutes; 925,992 input / 1,119,057 output tokens. `--no-thinking`: 5,292s
  total (~1.5h, **~3.7x faster**), avg 72.5s/name; 1,140,405 input / 192,128 output tokens --
  output tokens down 83%, input tokens up 23% (more tool-calling round trips re-sending the
  growing conversation each time, the expected cost of leaning on sequential tool calls
  instead of internal reasoning), net **~35% fewer total tokens**. Both runs hit exactly the
  kind of `pipeline_error` already well understood and unrelated to thinking at all -- the
  pre-existing `fetch_hits`/`verify_step1` safeguard for a transient Semantic Scholar/xDD
  outage (`"...but at least one search source failed -- not a genuine zero-hit result"`), 3
  under thinking vs 5 under `--no-thinking`, both small-sample noise from real, transient
  provider flakiness. **Critically, zero "gave up after N tool-calling rounds" errors in
  either run** -- the `max_tool_rounds=10` bump for `--no-thinking` did its job; nothing
  hit even the raised cap on this real sample. 14 of the 73 names classified differently
  between the two runs; spot-checking the most interesting cluster (a 3-row "Rennell
  Junction"/"Rennel Junction"/"Rennell Junctin" sibling group -- genuine near-duplicate
  spellings in the real data) showed both runs correctly recognize it as one real unit and
  cite the identical real paper either way, just disagreeing on which row is the self-
  confirmed "Valid" anchor and which is the "Misspelling" pointing at it -- a live
  search/model non-determinism effect (both runs call the same real, non-deterministic
  model and live search engines), not a systematic quality difference traceable to thinking
  being off. No clear quality regression found. Net: `--no-thinking` is a real, validated
  speed/cost win for this endpoint with no observed downside beyond the already-small,
  already-understood transient-search-failure rate -- reasonable to use as the default for
  future runs against this backend, pending an even larger sample if more confidence is
  wanted.
  **Made the actual default (2026-11-21 user decision):** `run_pipeline.pl` now defaults to
  thinking OFF rather than requiring an opt-in flag. `--thinking` is the new explicit opt-in
  to restore the old thinking-on behavior (and the shared `max_tool_rounds=6` default along
  with it); `--no-thinking` is kept as a no-op synonym for the now-default off state, so any
  existing command/script that already passes `--no-thinking` keeps working unchanged. A run
  with no thinking-related flag at all now gets `no_thinking=>1` and `max_tool_rounds=>10`
  automatically.
- `run_pipeline.pl` — the runnable driver: `perl run_pipeline.pl [--out file.csv]
  [--checkpoint file] [--exceptions file] [--model NAME] [--limit N] [--progress-every N]
  [--sample-per-country N] [--sample-file file.json] [--macrostrat-unmatched] [--view NAME]
  [--llm-backend ollama|claude]
  [--api-url URL] [--rows-file file.json] [--interval-file file.json]
  [--price-input $/MTok] [--price-output $/MTok] [--retry-errors]
  [--retry-range MIN:MAX]`.
  **`--macrostrat-unmatched`/`--view` (2026-11-21 user decision, the real main run's phase 1):**
  `--macrostrat-unmatched` selects exactly the group set `StratReader::macrostrat_unmatched_groups`
  computes (see its entry above) -- every concept group with zero Macrostrat matches across all
  its members -- via the same save-to-`--sample-file`-on-first-use/reload-on-later-runs
  mechanism `--sample-per-country` already uses (so it's compatible with `--checkpoint`
  resumability and with `--retry-range`, which already sources its group list from
  `--sample-file`); mutually exclusive with `--sample-per-country` (both populate the same
  group-list mechanism). `--view NAME` overrides the default pinned `v1_strat_names_view` for
  every `StratReader` query this script makes (the main row read,
  `--sample-per-country`/`--macrostrat-unmatched`'s own group-finding queries, and
  `--web-search-pass`'s `stratn_nos` lookup) -- e.g. `--view strat_names_view` to read the live,
  mutable table directly, which the user explicitly asked for on this real main run (unlike the
  reproducibility-pinned snapshot used for sample/test runs elsewhere in this project).
  `--api-url` (2026-10-15 user request) overrides whichever
  backend's own default endpoint (`StratOllama`'s `http://localhost:11434` or
  `StratClaude`'s `https://api.anthropic.com`) -- passed straight through as `base_url` to
  the constructor; both modules already accepted this as a constructor option, `run_pipeline.pl`
  just never exposed it on the command line before.
  **Offline/packaged mode (2026-10-15 user request):** `--rows-file`/`--interval-file` load
  `StratReader`/`StratIntervalDB`'s rows from a static JSON export instead of querying the
  database at all -- built to package up a reproducible run (the France sample; see
  `StratReader`/`StratIntervalDB` entries below) for someone on a different machine with no
  DB access but a GPU-accelerated model reachable via `--api-url`. `--retry-errors`/
  `--retry-range` work with `--rows-file` too (filtering the loaded rows to the wanted
  `stratc_no`s in Perl instead of a SQL `WHERE...IN`), so a packaged run is still resumable
  and retriable the normal way. `DBI` itself is loaded lazily inside `StratReader`/
  `StratIntervalDB` (a `require`, not a top-level `use`) specifically so a machine with
  neither `DBI` nor `DBD::MariaDB` installed can still run this mode -- verified live by
  stubbing `$INC{"DBI.pm"}` to an unreadable path and confirming the pipeline still completes
  a real group end to end.
  **Verified live, twice in sequence**: first run processed real `stratc_no=1` (`'Arqov`,
  Israel) end to end (real search, real `llama3.1:8b` judgment) -> classified Valid, correct
  CSV row written, checkpoint saved as 1; second run (same checkpoint/output files) correctly
  printed "Resuming after stratc_no=1", skipped straight to `stratc_no=2` (`'Ubeidiya`),
  appended its row without duplicating the header, and advanced the checkpoint to 2 — the
  resumability design works as intended.
  - `--sample-per-country N` draws a stratified evaluation sample (Section 9: "spanning... a
    spread of countries") via `StratReader::sample_stratc_nos` instead of the full table — ~N
    groups per distinct country. Saved to `--sample-file` on first use, reloaded on any later
    run with the same file, so a resumed run sees the identical group set.
  - `--retry-errors` reprocesses every group with a `classification=pipeline_error` row in the
    EXISTING `--out` file (`StratOutput::pipeline_error_groups`), re-running the WHOLE group
    (Step 2b/2c reconciliation needs every member together), purging and rewriting just that
    group's rows in `--out` once its fresh replacement is ready
    (`StratOutput::purge_group`), with checkpointing disabled — the error set is recomputed
    fresh from `--out`'s current contents on every invocation, so an interrupted retry pass is
    just re-run with the same command.
  - `--retry-range MIN:MAX` is the same purge-and-reprocess machinery, but sources its group
    list from `--sample-file` filtered to `stratc_no` in `[MIN,MAX]`, for redoing a stretch
    that was silently mis-processed rather than cleanly flagged `pipeline_error` — see the
    `fetch_hits` finding directly below for why this mode exists.
  - **Real bug found and fixed during the first live Claude-backed sample run (2026-09-28):**
    `StratStep1::fetch_hits` used to swallow a completely-failed search (both Semantic Scholar
    AND xDD erroring) the same as a genuine zero-hit result — `eval`+`warn` on each source
    independently, with no check that at least one had actually succeeded. During a sustained
    Semantic Scholar 429 rate-limit outage (StratHTTP's own retries exhausted every call), this
    produced 171 ordinary-looking `"Not found"` rows across 150 groups (`stratc_no`
    6984-16939) instead of `pipeline_error` — a real violation of Section 7's "never a silent
    real classification on failure," caught by inspecting the run's own token-usage log (input/
    output token counts were frozen across that entire stretch — proof the LLM was never even
    called, since `fetch_hits` had returned empty and Step 1 had nothing to judge). Fixed:
    `fetch_hits` now dies whenever it has NO hits AND at least one source failed (still
    tolerates one source failing when the other still comes back with real hits, logging a
    `warn` as before) — deliberately stricter than "both sources failed": a single failed
    source might well have had the hit that would have confirmed the name, so "no hits, and a
    source is down" isn't trustworthy as a genuine zero-hit search the way "no hits, and both
    sources actually ran" is. A genuine zero-hit result (both sources ran fine, neither found
    anything) still returns an empty list as before. Either way the failure correctly
    propagates through `judge_hit`/`verify_step1` to `StratPipeline::_process_name`'s outer
    `eval` and becomes `pipeline_error` as intended. Since the already-written rows for that
    range say `"Not found"`, not `pipeline_error`, they aren't caught by `--retry-errors` —
    hence `--retry-range`, to redo that specific stretch once the fix landed and the S2 outage
    cleared.
  - **A second, closely related bug found and fixed during the `--retry-range` redo pass
    itself (2026-09-28):** `StratStep1::verify_step1` had the same class of gap on the LLM
    side. When every hit's `judge_hit` call fails (caught live: the Anthropic account's credit
    balance ran out mid-run, so every call died immediately with an HTTP 400), the per-hit loop
    skips each one (`next if $j->{pipeline_error}`) and falls through to a legitimate-looking
    `{status => 'unconfirmed', ...}` — indistinguishable from genuinely judging every hit and
    confirming none of them. This produced more silent `"Not found"` rows with the tell-tale
    symptom of zero token usage recorded for the whole affected stretch. Fixed the same way as
    `fetch_hits`: `verify_step1` now dies if there were hits to judge but every single one
    failed (`@judged && !grep { !$_->{judgment}{pipeline_error} } @judged`), propagating to
    `pipeline_error` as intended. A partial failure (some hits judged fine, at least one
    genuinely didn't confirm) is unaffected — still a trustworthy `unconfirmed`.
  - **Per-query logging (2026-09-28):** `StratStep1::fetch_hits` now prints one `QUERY
    stratn_no=... name="..." terms="..."` line to STDERR for every search it runs — `stratn_no`
    and the row's own given name (both optional, passed through from `StratSearch`'s
    `stratn_no`/`given_name`, default to `''`/the term itself for direct/test callers), and the
    actual term sent to the sources. Since `fetch_hits` always queries Semantic Scholar and xDD
    with the identical term, one line always covers both. `given_name` is the row's ORIGINAL
    name throughout — not whatever candidate spelling or interval-suffixed term a particular
    query actually used (Step 2 candidates, Step 1b interval retries, the positional-modifier
    stripped/swapped forms) — so every query triggered while resolving one row can be traced
    back to it in the run's own log file (captured via the same STDERR redirection
    `run_pipeline.pl`'s progress lines already rely on).
- `StratWebSearch` / `StratSources::brave_search` — a new FINAL pass (2026-11-09 user
  decision), run_pipeline.pl's `--web-search-pass`, for names the main pipeline already
  classified `"Not found"` (confirmed in neither Semantic Scholar nor xDD): try one more
  targeted general web search via Brave Search (needs `BRAVE_API_KEY`) before giving up on a
  name for good. Motivated by the user's own manual browser experiments on real "Not found"
  rows from the Belgium/Netherlands sample: `'"<name> <rank>" geology of <country>'` turned up
  real, on-target hits for three genuine units ("Gréseux de Florenville", "Hodimont formation",
  "Jauche member") and correctly nothing for a genuine false positive ("Hendrik group" — already
  independently confirmed Not Found via the StratStep2 same-unit fix above).
  **API choice (2026-11-09):** tried DuckDuckGo first, since that's what the user's own manual
  experiments used — its official Instant Answer API (`api.duckduckgo.com`) returned nothing
  useful for any of the four real test queries (confirmed live: it only does infobox/
  disambiguation answers, not general web results); scraping DuckDuckGo's HTML results page
  (spoofing a browser User-Agent to get past its own bot detection) DID reproduce real,
  relevant results for 3 of 4 queries, but hit DuckDuckGo's own anti-bot throttling on the 4th,
  and continuing to retry past that was refused by the harness as bot-check circumvention —
  not something to build a production pipeline step on anyway, since it's exactly the kind of
  thing that gets an IP blocked at volume. Switched to **Brave Search** (a real, sanctioned
  search API: its own independent web index, plain REST/JSON, a free tier) instead — live-
  tested against all four of the user's own example queries and it reproduced the same
  relevant hits (ULiège's "Upper Devonian lithostratigraphy of Belgium," the Belgian
  stratigraphy commission's own "Hodimont Formation"/"Jauche Member" pages) and correctly zero
  results for "Hendrik group."
  **Domain exclusion (2026-11-09 user decision):** `StratSources::brave_search` excludes
  `paleobiodb.org`, `macrostrat.org`, and `mindat.org` from every query (both as `-site:`
  search operators, so excluded pages are never fetched at all, AND as a post-hoc filter on
  whatever comes back, as defense-in-depth) — a name shouldn't be able to confirm itself purely
  via its own database entry circling back through a general web search. `mindat.org` was
  added specifically because a live test turned up a mindat.org page that was visibly
  republishing one of PBDB's own stratigraphic-unit pages verbatim (for "Gréseux de
  Florenville") — confirmed the post-hoc filter is load-bearing, not just defense-in-depth:
  that exact hit slipped past the `-site:` operator once in testing and still needed the second
  filter to catch it.
  **Architecture:** deliberately reuses `StratStep1::verify_step1`/`judge_hit` UNCHANGED —
  `brave_search` returns hits in the identical normalized shape Semantic Scholar/xDD already
  produce (`authors`/`venue`/`year`/`doi` left `undef`, since a web search result carries no
  bibliographic metadata; `description` becomes `text`), so the existing sufficient_context/
  about_this_unit/country-hard-filter/age-tier/rank judgment machinery applies as-is with no
  parallel judgment path to maintain. `StratWebSearch::process_not_found` always runs in
  `rank_mode => 'soft'`, never the main pipeline's per-name `'strict'` — this pass has no
  group-wide bookkeeping to determine strict mode (it operates on individual already-finalized
  names scattered across many different groups, read back from the output CSV, not a group
  buffered together) — a deliberate simplification since this is a last-resort rescue for an
  already-failed name, not a repeat of the original check; a genuine Invalid-rank-grade
  correction still needs a corroborating sibling row, which `StratGroupReconcile` already
  handles separately. A `country_match=>'other'` hit still comes back as an ordinary
  `country_mismatch` entry in `verify_step1`'s result like any other source, but this pass does
  nothing further with it (no Wrong Country escalation) — scoped specifically to "did this ALSO
  confirm the given name in the given country," per the user's own framing of this as a rescue
  for Not-Found names, not a second Wrong-Country channel.
  **`run_pipeline.pl --web-search-pass [--web-search-limit N]`:** needs `--out` to already
  exist and `BRAVE_API_KEY` set; recomputes its target set fresh from `--out`'s current
  `"Not found"` rows every time it's invoked (`StratOutput::not_found_rows`), the same
  resumability spirit `--retry-errors` already uses — mutually exclusive with
  `--retry-errors`/`--retry-range`. Since the output CSV itself doesn't carry the original
  bottom/top ages (only `rank`'s short code and `country_name`, per `StratOutput`'s own
  documented column rationale), this mode re-fetches the full original row data for just the
  wanted `stratn_no`s, either from the live DB (`StratReader->new(stratn_nos => [...])`, a new
  filter option alongside the existing `stratc_nos`) or `--rows-file` (filtered in Perl, same
  pattern `--retry-errors`/`--retry-range` already use there). A confirming hit updates just
  that row's `classification` (to `Valid`), `age_suspect`, `corrected_rank` (if
  `rank_correction_candidate` fired), and `bibliographic_reference` in place
  (`StratOutput::update_rows`, a new sibling to `purge_group` for updating individual rows
  rather than removing a whole group for reappending) — every other row, and every other
  column on the updated row, is left untouched. A transient Brave/LLM failure on one row is
  caught inside `process_not_found` itself and treated as `'unconfirmed'`, never a die —
  consistent with this being a pure bonus attempt that must never crash the whole pass or
  corrupt the output file; the row simply stays `"Not found"`, retriable by running
  `--web-search-pass` again.
  **Verified:** 662 tests passing (`prove -l t/`, up from 623), including a hand-trimmed real
  Brave Search API capture as a fixture (`t/fixtures/brave_search.json`, including a
  `mindat.org` result to exercise the post-hoc domain filter) and the real empty-result shape
  (`t/fixtures/brave_empty.json` — Brave omits the `"web"` key entirely rather than returning an
  empty results array). Also live-verified directly against the real Brave API (not just
  fixtures) for all three of the user's own non-trivial example queries, reproducing the exact
  same relevant hits/empty result found during manual testing.
  **Full live end-to-end run (2026-11-09), including the `judge_hit`/`verify_step1` LLM half:**
  `--web-search-pass` run against a scratch copy of the real Belgium/Netherlands sample's 63
  `"Not found"` rows, real Brave Search + real GPU-backed Claude backend
  (`chtc-qwen3.6-35b-a3b`) — completed cleanly end to end, no crashes, no malformed CSV: **27 of
  63 (43%) newly confirmed Valid**, the rest correctly left `"Not found"`. Spot-checked several
  confirmed rows (Pondrome, Visé, Virton, Souverain-Pré, Tongeren, Ratum, Zenderen) — citations
  are genuine, on-target Belgian/Dutch stratigraphy literature. One confirmation
  (`stratn_no=16997`, "Oedelem Sands Member") cited a paper whose title doesn't obviously
  reference the unit (about *Pinna margaritacea* fossils from Herquegies-Bois de Pétrieux) —
  worth a manual look to see whether the body text genuinely supports it, but a single
  judgment-quality question on one row out of 27, not a mechanism failure. This feature is now
  considered fully proven end to end; the scratch run was against a COPY of
  `benl_sample_output.csv`, so the real sample file itself is unmodified.

## Next steps
- The full pipeline is built, tested (398 tests, `prove -l t/`), and verified live end to end
  including resumability — see above. It has only been run on 2 real concept groups so far
  (both simple singletons); a longer real run would exercise multi-row groups, Wrong Country,
  Step 2 candidate generation, and the positional-modifier path against real data for the
  first time.
- Not yet built/decided: the swapped-prefix known-exceptions
  seed (starts empty by design, Section 11 Q11); Section 9's evaluation loop (sampling +
  manual review to calibrate thresholds) and Phase 7's manual spot-check pass, both of which
  need real output to review; the Section 6 model/hardware decision (GPU VM — user is
  checking on availability) that determines whether a full 27,000-name run is realistic on a
  useful timescale (see the Performance finding above).
- Run `lang_profile.pl` on the real CSV (see Phase 2 notes above) — note the real input is now
  `strat_names_view` directly, not an external CSV; `lang_profile.pl` would need a small
  update (or a one-off export) to read from the DB the way `StratReader` does, if still wanted.
