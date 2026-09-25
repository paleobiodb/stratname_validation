package StratSearch;
# Shared "search one candidate spelling, retry via Step 1b if empty" helper
# (Section 2 Step 2 / Section 3): a fresh S2+xDD search, and only if that's
# empty, the interval-enriched retry. Used anywhere a candidate SPELLING (not
# just the original given name) needs the same treatment as Step 1's own
# bare-name query -- currently StratStep2 (misspelling candidates) and
# StratPositionalModifier (the both-forms check), factored out here rather
# than duplicated once it was needed a second time.
use strict; use warnings;
use StratStep1 qw(fetch_hits);
use StratStep1b qw(search_with_interval_retry);
use Exporter 'import';
our @EXPORT_OK = qw(hits_for_candidate);

# hits_for_candidate($candidate_name, s2_http=>, xdd_http=>, bottom=>, top=>, db=>)
# -> list of hits.
sub hits_for_candidate {
  my ($cand, %o) = @_;
  my @hits = fetch_hits($cand, $o{s2_http}, $o{xdd_http});
  return @hits if @hits;
  my $r = search_with_interval_retry(
    name => $cand, bottom => $o{bottom}, top => $o{top}, db => $o{db},
    search => sub { fetch_hits($_[0], $o{s2_http}, $o{xdd_http}) },
  );
  return @{ $r->{hits} };
}

1;
