package StratSearch;
# Written by Claude, under the guidance of Michael McClennen.
# Shared "search one candidate spelling, retry via Step 1b if empty" helper
# (Section 2 Step 2 / Section 3): a fresh S2+xDD search, and only if that's
# empty, the interval-enriched retry. Used anywhere a candidate SPELLING (not
# just the original given name) needs the same treatment as Step 1's own
# bare-name query -- currently StratStep2 (misspelling candidates) and
# StratPositionalModifier (the both-forms check), factored out here rather
# than duplicated once it was needed a second time.
use strict; use warnings;
use StratStep1 qw(fetch_hits);
use StratStep1b qw(search_with_interval_retry candidate_intervals);
use Exporter 'import';
our @EXPORT_OK = qw(hits_for_candidate);

# Cap on how many candidate intervals the Step 1b sweep below will try, on
# top of skipping the one already tried by the term ladder itself
# (2026-09-29 user decision: "tune down the interval-sweep fan-out" -- a
# broad given age range can overlap many named intervals, e.g. 8+ for one
# real name caught live during a full sample run, each one a full extra
# search-source round trip; against S2 specifically that volume was enough
# to exhaust the rate-limit retry budget and turn into a real pipeline_error).
our $MAX_INTERVAL_SWEEP = 2;

# hits_for_candidate($candidate_name, s2_http=>, xdd_http=>, bottom=>, top=>, db=>,
#   stratn_no=>, given_name=>, country_name=>) -> list of hits.
# `stratn_no`/`given_name` are passed straight through to every fetch_hits call
# made here purely for fetch_hits' own per-query STDERR log line -- this is
# the row's own identity, not the candidate spelling being tried this round.
#
# Term ladder (2026-09-28/29 user decisions), most specific query first, each
# rung tried only if the previous one came up empty:
#   1. candidate name + `country_name` + narrowest overlapping age interval
#      (via StratStep1b::candidate_intervals) + fossils -- maximally specific,
#      to cut homonym/irrelevant noise before an LLM ever sees a hit. Neither
#      source requires every query word to be present (both rank on term
#      overlap), so asking for more is normally safe.
#   2. bare candidate name + fossils -- a genuine hit's text might just not
#      happen to state the country or interval explicitly.
#   3. Step 1b's sweep over OTHER candidate intervals (no country term -- that
#      has its own dedicated rung below), skipping the narrowest (already
#      tried in rung 1) and capped at $MAX_INTERVAL_SWEEP further candidates
#      rather than every single overlapping interval unconditionally (a broad
#      given age range can overlap many named intervals -- 8+ for one real
#      name caught live -- and each one is a full extra search-source round
#      trip; against S2 specifically that volume was enough to exhaust the
#      rate-limit retry budget and turn into a real pipeline_error).
#   4. candidate name + country_name alone, no interval at all -- distinct
#      from rung 1, which always paired country WITH the narrowest interval;
#      a hit might state the country but not fit neatly into any candidate
#      interval name, or the rung-3 sweep may have been capped before
#      reaching the one it does fit.
#   5. the bare candidate name with NO extra terms at all, not even the
#      standing "fossils" term (`fetch_hits(..., no_fossils => 1)`) --
#      absolute last resort, unconditional (tried even with no country/age
#      context at all): a hit can be genuinely about the unit without its
#      text ever using that exact word.
# Only if every rung is empty does this give up (empty list).
sub hits_for_candidate {
  my ($cand, %o) = @_;
  my $country = (defined $o{country_name} && length $o{country_name}) ? $o{country_name} : undef;
  my ($interval) = (defined $o{db} && defined $o{bottom} && defined $o{top})
    ? candidate_intervals($o{db}, $o{bottom}, $o{top}) : ();
  my @extra = grep { defined } ($country, $interval);

  my @hits = fetch_hits($cand, $o{s2_http}, $o{xdd_http}, stratn_no => $o{stratn_no},
    given_name => $o{given_name}, extra_terms => \@extra, filter_name => $cand);
  return @hits if @hits;

  if (@extra) {
    @hits = fetch_hits($cand, $o{s2_http}, $o{xdd_http},
      stratn_no => $o{stratn_no}, given_name => $o{given_name}, filter_name => $cand);
    return @hits if @hits;
  }

  # filter_name => $cand here (not the interval-appended query string
  # search_with_interval_retry actually sends) -- see fetch_hits' own doc
  # comment: a genuine hit about $cand shouldn't be rejected just for not
  # also stating the appended interval verbatim.
  my $r = search_with_interval_retry(
    name => $cand, bottom => $o{bottom}, top => $o{top}, db => $o{db},
    skip => (defined $interval ? 1 : 0), max => $MAX_INTERVAL_SWEEP,
    search => sub { fetch_hits($_[0], $o{s2_http}, $o{xdd_http},
      stratn_no => $o{stratn_no}, given_name => $o{given_name}, filter_name => $cand) },
  );
  return @{ $r->{hits} } if @{ $r->{hits} };

  # Last resort: country alone, no interval at all (2026-09-29 user decision).
  # Distinct from the very first enriched attempt, which always paired country
  # WITH the narrowest interval -- a hit might state the country but not fit
  # neatly into any of our candidate interval names (or the interval sweep
  # above was capped before reaching the one it does fit).
  if (defined $country) {
    @hits = fetch_hits($cand, $o{s2_http}, $o{xdd_http}, stratn_no => $o{stratn_no},
      given_name => $o{given_name}, extra_terms => [$country], filter_name => $cand);
    return @hits if @hits;
  }

  # Absolute last resort: the bare name, no "fossils" term, no extra terms at
  # all (2026-09-29 user decision) -- a genuine hit's text might simply never
  # use that exact word.
  return fetch_hits($cand, $o{s2_http}, $o{xdd_http}, stratn_no => $o{stratn_no},
    given_name => $o{given_name}, filter_name => $cand, no_fossils => 1);
}

1;
