# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratAge qw(age_tier era_of era_threshold);

is(era_of(10), 'Cenozoic'); is(era_of(66), 'Cenozoic', '66 is Cenozoic');
is(era_of(100), 'Mesozoic'); is(era_of(300), 'Paleozoic'); is(era_of(1000), 'Precambrian');
is(era_threshold(10), 5); is(era_threshold(100), 10); is(era_threshold(300), 20);
is(era_threshold(1000), undef);

sub tier { my $r = age_tier(@_); $r->{tier} }

# Cenozoic (5 Ma)
is(tier(20, 10, 22, 8), 1, 'both within 5');
is(tier(20, 10, 25, 10), 1, 'exactly at threshold is close');
is(tier(20, 10, 40, 19), 2, 'overlap by a sliver, bottom far -> suspect (plan example: 10-20 vs 19-40)');
is(tier(20, 10, 40, 30), 3, 'no overlap, both beyond threshold -> clearly different');
is(tier(20, 10, 26, 10), 1,
  'given [10,20] nested inside hit [10,26]: given is tighter, not suspect despite one bound being far');
is(tier(20, 10, 60, 11), 2, 'top close, bottom far, no overlap -> suspect, not tier 3');

# Containment asymmetry (per the plan refinement): only the GIVEN range being
# LOOSER than the hit is suspect; the given range being TIGHTER (nested inside a
# broader, less-specific hit) never is, no matter how far apart the bounds are.
is(tier(95, 85, 200, 50), 1,
  'given [85,95] fully nested in a much broader hit [50,200] -> clean, hit is just vague');
is(tier(200, 50, 95, 85), 2,
  'reverse: given [50,200] is the LOOSER one, hit [85,95] nested inside it -> suspect');
# Mesozoic (10) / Paleozoic (20)
is(tier(100, 90, 108, 95), 1, 'Mesozoic 10 Ma');
is(tier(100, 90, 112, 95), 2, 'Mesozoic just over');
is(tier(400, 380, 415, 395), 1, 'Paleozoic 20 Ma');
is(tier(400, 380, 440, 425), 3, 'Paleozoic clearly different');
# straddles era boundary: bottom Mesozoic (10), top Cenozoic (5)
is(tier(70, 60, 78, 64), 1, 'straddle: per-bound thresholds (8<=10, 4<=5)');
is(tier(70, 60, 78, 66), 2, 'straddle: top diff 6 > 5');

# Precambrian: needs period lookup
is_deeply(age_tier(1800, 1600, 1750, 1650), { tier => undef, status => 'needs_period_lookup' }, 'no callback');
my $po = sub { $_[0] >= 1600 ? 'Paleoproterozoic' : $_[0] >= 1000 ? 'Mesoproterozoic' : 'Neoproterozoic' };
is(tier(1800, 1650, 1700, 1610, period_of => $po), 1, 'same periods');
is(tier(1800, 1650, 1200, 1100, period_of => $po), 3, 'different periods, no overlap');
is(tier(1800, 1650, 1750, 1100, period_of => $po), 2, 'one period matches, ranges overlap');
done_testing;
