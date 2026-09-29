package StratAge;
# Written by Claude, under the guidance of Michael McClennen.
# Three-tier age comparison (plan Section 2 / Q4). Pure code, no LLM.
#   1 = both bounds close      -> Valid, clean
#   2 = otherwise              -> Valid, "Age suspect"
#   3 = clearly different      -> no overlap AND both bounds beyond threshold
# Ages are Ma; "bottom" is the older (larger) bound, "top" the younger.
use strict; use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(age_tier era_of era_threshold);

# Era boundaries (Ma). Provisional constants; replace with lookups against the
# interval-age DB once it is reachable. An age exactly on a boundary belongs to
# the younger era.
our @ERAS = ( [ 66, 'Cenozoic', 5 ], [ 251.9, 'Mesozoic', 10 ], [ 538.8, 'Paleozoic', 20 ] );

sub era_of {
  my ($age) = @_;
  for my $e (@ERAS) { return $e->[1] if $age <= $e->[0] }
  return 'Precambrian';
}

# Numeric threshold for the era containing $age; undef for the Precambrian.
sub era_threshold {
  my ($age) = @_;
  for my $e (@ERAS) { return $e->[2] if $age <= $e->[0] }
  return undef;
}

# age_tier($gb, $gt, $hb, $ht, period_of => sub { name of the period containing an age })
# Returns { tier => 1|2|3 } or { tier => undef, status => 'needs_period_lookup' }
# when a given bound is Precambrian and no period_of callback was supplied.
# Each bound is judged against the threshold of the era of its own GIVEN age, so a
# range straddling an era boundary uses a different threshold per bound.
#
# The given range being a TIGHTER subset of the hit's range is never "Age suspect"
# -- only the given range being LOOSER than (extending beyond) what the hit
# actually supports is. A precise given age nested inside a broader, less-specific
# hit range isn't a discrepancy with the given age; it's just the hit being vague.
# Checked first, and unconditionally (no threshold/magnitude gate, no period
# lookup needed): containment alone is clean regardless of how far the hit's own
# bounds sit from the given ones.
sub age_tier {
  my ($gb, $gt, $hb, $ht, %o) = @_;
  return { tier => 1 } if $gt >= $ht && $gb <= $hb;

  my ($close_b, $close_t);
  for my $pair ([$gb, $hb, \$close_b], [$gt, $ht, \$close_t]) {
    my ($g, $h, $out) = @$pair;
    my $thr = era_threshold($g);
    if (defined $thr) { $$out = abs($g - $h) <= $thr ? 1 : 0; next }
    my $po = $o{period_of} or return { tier => undef, status => 'needs_period_lookup' };
    my ($pg, $ph) = ($po->($g), $po->($h));
    $$out = (defined $pg && defined $ph && $pg eq $ph) ? 1 : 0;
  }
  return { tier => 1 } if $close_b && $close_t;
  my $overlap = ($hb > $gt && $ht < $gb) ? 1 : 0;
  return { tier => 3 } if !$overlap && !$close_b && !$close_t;
  return { tier => 2 };
}

1;
