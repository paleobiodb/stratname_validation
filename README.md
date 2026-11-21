# Stratigraphic name verification

A pipeline that checks PBDB's ~27,000 stratigraphic names (formations, members,
groups, etc.) against the published literature and classifies each one as:

1. **Valid** — a real, recognized unit at the given rank (optionally flagged
   **Age suspect** if the literature's stated age doesn't closely match the
   given age bounds).
2. **Misspelling** — a corrupted form of a real unit, with the correct
   spelling and a supporting citation when no valid sibling already names it.
3. **Invalid rank** — the name is real, but not attested in the literature at
   this specific rank.
4. **Wrong country** — the name is real and correctly spelled, but confirmed
   only for a different country than given.
5. **Not found** — no literature evidence either way.

Names that are variants of the same real unit but not spelling errors — a
translation into another language, a hyphenation/compounding difference, an
archaic spelling, or a different rock-type word for the same unit — get their
own **Additional name** classification instead of being forced into
Misspelling.

Non-English names also get a best-effort English translation, and a
corrected rank is reported whenever the evidence clearly supports one.

See `strata-name-verification-plan.md` for the full design and
`CLAUDE.md` for the detailed build history, decisions, and the current state
of every module.

## Running it

```
perl run_pipeline.pl --out output.csv --checkpoint checkpoint.txt \
  --exceptions exceptions.json [--llm-backend ollama|claude] [options]
```

Reads `pbdb.v1_strat_names_view` by default (a pinned snapshot of PBDB's
stratigraphic names), searches Semantic Scholar and xDD for supporting
literature, and uses an LLM (local via Ollama, or a Claude-API-compatible
backend) to judge the results. Resumable: writes output incrementally per
concept group and checkpoints progress, so an interrupted run picks back up
where it left off.

Run `perl run_pipeline.pl --help` or see the comment block at the top of
`run_pipeline.pl` for the full set of options (sampling, retries, the final
Brave-Search rescue pass, offline/packaged mode, etc.).

## Tests

```
prove -l t/
```

Non-core Perl dependency: `Text::CSV` (plus `DBI`/`DBD::MariaDB` for live
database access — not needed in offline/packaged mode).
