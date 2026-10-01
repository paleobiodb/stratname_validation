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
# No $db (a caller with no interval-age database available at all, e.g. no
# `db` option given to StratSearch::hits_for_candidate) -> empty list, same
# graceful "nothing to offer" response as StratIntervalDB's own undef
# bottom/top guard, rather than a fatal method-call-on-undef error.
sub candidate_intervals {
  my ($db, $bottom, $top) = @_;
  return () unless defined $db;
  return $db->overlapping_intervals($bottom, $top);
}

# search_with_interval_retry(name => $name, bottom => $bottom, top => $top,
#   db => $interval_db, search => sub($query) { list of hits, empty if none },
#   skip => 0, max => undef)
# Tries "$name $interval" for each candidate interval in turn (most specific
# first), stopping at the first query that returns hits. `skip` drops that
# many leading (narrowest) candidates first -- for a caller (StratSearch) that
# already tried the single narrowest interval itself, so this sweep doesn't
# redundantly repeat it. `max`, applied AFTER the skip, caps how many
# candidates this sweep will try at all (2026-09-29 user decision: "tune down
# the interval-sweep fan-out" -- a broad given age range can overlap many
# named intervals, e.g. 8+ for one real name caught live, each one a full
# extra search-source round trip; undef/0 means no cap, the original
# unbounded behavior). Returns { hits => \@hits, interval => $interval_or_undef
# } -- an empty hits list with interval => undef means every tried candidate
# (after skip/max) came up empty, i.e. fall through to Step 2.
sub search_with_interval_retry {
  my (%o) = @_;
  my @candidates = candidate_intervals($o{db}, $o{bottom}, $o{top});
  splice(@candidates, 0, $o{skip}) if $o{skip};
  splice(@candidates, $o{max}) if $o{max} && @candidates > $o{max};
  for my $interval (@candidates) {
    my @hits = $o{search}->("$o{name} $interval");
    return { hits => \@hits, interval => $interval } if @hits;
  }
  return { hits => [], interval => undef };
}

1;
