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

# hits_for_candidate($candidate_name, s2_http=>, xdd_http=>, bottom=>, top=>, db=>,
#   stratn_no=>, given_name=>, country_name=>) -> list of hits.
# `stratn_no`/`given_name` are passed straight through to every fetch_hits call
# made here purely for fetch_hits' own per-query STDERR log line -- this is
# the row's own identity, not the candidate spelling being tried this round.
#
# Term ladder (2026-09-28 user decision): tries the most specific query first
# -- the candidate name plus `country_name` and the narrowest age interval
# overlapping bottom/top (via StratStep1b::candidate_intervals) as extra
# terms, on top of fetch_hits' own standing "fossils" term -- since neither
# source requires every query word to be present (both rank on term overlap),
# so asking for more is normally safe and narrows down homonyms/irrelevant
# hits. But a genuine hit whose text doesn't happen to state the country or
# interval explicitly shouldn't be missed just because the query asked for
# too much, so an empty result drops back to the bare name+fossils query
# before giving up. Only THEN, if that's also empty, falls through to Step
# 1b's own broader sweep over every other candidate interval (unchanged from
# before this term-ladder existed -- no country term there, since country
# alone already had its own dedicated attempt above).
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
    search => sub { fetch_hits($_[0], $o{s2_http}, $o{xdd_http},
      stratn_no => $o{stratn_no}, given_name => $o{given_name}, filter_name => $cand) },
  );
  return @{ $r->{hits} };
}

1;
