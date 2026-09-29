package StratStep1b;
# Written by Claude, under the guidance of Michael McClennen.
# Step 1b: interval-enriched retry (plan Section 2). If Step 1's bare-name search
# finds nothing, retry with "name + interval" for each named interval overlapping
# the given numeric age range, before falling through to Step 2's candidate
# generation. The reverse lookup (numeric range -> overlapping interval names) is
# deterministic and code-side, unlike Step 1's own age interpretation, which reads
# a hit's free text; no LLM is needed here, since the given boundaries are already
# clean, structured input. Applies equally when re-searching a Step 2 misspelling
# candidate, not just the original name -- callers just pass the candidate spelling
# as `name`.
use strict; use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(candidate_intervals search_with_interval_retry);

# candidate_intervals($db, $bottom, $top) -> list of interval names overlapping
# the given range, most specific (narrowest span) first. Thin passthrough to
# StratIntervalDB::overlapping_intervals, named for this step's own vocabulary.
sub candidate_intervals {
  my ($db, $bottom, $top) = @_;
  return $db->overlapping_intervals($bottom, $top);
}

# search_with_interval_retry(name => $name, bottom => $bottom, top => $top,
#   db => $interval_db, search => sub($query) { list of hits, empty if none })
# Tries "$name $interval" for each candidate interval in turn (most specific
# first), stopping at the first query that returns hits. Returns
# { hits => \@hits, interval => $interval_or_undef } -- an empty hits list with
# interval => undef means every candidate was exhausted with nothing found, i.e.
# fall through to Step 2.
sub search_with_interval_retry {
  my (%o) = @_;
  my @candidates = candidate_intervals($o{db}, $o{bottom}, $o{top});
  for my $interval (@candidates) {
    my @hits = $o{search}->("$o{name} $interval");
    return { hits => \@hits, interval => $interval } if @hits;
  }
  return { hits => [], interval => undef };
}

1;
