# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratIntervalDB;

# Small fixture mimicking real interval_data rows (see CLAUDE.md / live pbdb table),
# including a same-span-different-scale pair (Ediacaran/Vendian) to exercise the
# scale_no tie-break, and a same-name-different-scale pair (M10n-style) to exercise
# lookup_age's tie-break.
my @rows = (
  { interval_name => 'Cenozoic',        bottom_age => 66,      top_age => 0,      scale_no => 1 },
  { interval_name => 'Mesozoic',        bottom_age => 251.9,   top_age => 66,     scale_no => 1 },
  { interval_name => 'Paleozoic',       bottom_age => 538.8,   top_age => 251.9,  scale_no => 1 },
  { interval_name => 'Campanian',       bottom_age => 83.6,    top_age => 72.2,   scale_no => 1 },
  { interval_name => 'Maastrichtian',   bottom_age => 72.2,    top_age => 66,     scale_no => 1 },
  { interval_name => 'Proterozoic',     bottom_age => 2500,    top_age => 538.8,  scale_no => 1 },
  { interval_name => 'Neoproterozoic',  bottom_age => 1000,    top_age => 538.8,  scale_no => 1 },
  { interval_name => 'Mesoproterozoic', bottom_age => 1600,    top_age => 1000,   scale_no => 1 },
  { interval_name => 'Paleoproterozoic',bottom_age => 2500,    top_age => 1600,   scale_no => 1 },
  { interval_name => 'Statherian',      bottom_age => 1800,    top_age => 1600,   scale_no => 1 },
  { interval_name => 'Ediacaran',       bottom_age => 635,     top_age => 538.8,  scale_no => 1 },
  { interval_name => 'Vendian',         bottom_age => 635,     top_age => 538.8,  scale_no => 210 },
  { interval_name => 'M10n',            bottom_age => 10,      top_age => 9,      scale_no => 5 },
  { interval_name => 'M10n',            bottom_age => 11,      top_age => 9.5,    scale_no => 50 },
);

my $db = StratIntervalDB->new(rows => \@rows);

# lookup_age
is_deeply($db->lookup_age('campanian'), { interval_name => 'Campanian', bottom_age => 83.6, top_age => 72.2 },
  'case-insensitive exact match');
is($db->lookup_age('Not A Real Interval'), undef, 'miss -> undef');
is($db->lookup_age(undef), undef, 'undef name -> undef');
is($db->lookup_age('m10n')->{bottom_age}, 10, 'duplicate name across scales -> lowest scale_no wins');

# period_of
is($db->period_of(75), 'Campanian', 'narrowest containing interval');
is($db->period_of(1700), 'Statherian', 'picks period over its containing era');
is($db->period_of(600), 'Ediacaran', 'span tie -> lowest scale_no wins (Ediacaran over Vendian)');
is($db->period_of(5000), undef, 'no containing interval -> undef');

# overlapping_intervals: given range 90-60 Ma
my @ov = $db->overlapping_intervals(90, 60);
is_deeply(\@ov, ['Maastrichtian', 'Campanian', 'Cenozoic', 'Mesozoic'],
  'overlapping intervals, narrowest span first');
is_deeply([$db->overlapping_intervals(10000, 9000)], [], 'no overlap -> empty list');

# wired as StratAge's period_of callback
require StratAge;
my $po = sub { $db->period_of($_[0]) };
is_deeply(StratAge::age_tier(1800, 1650, 1700, 1610, period_of => $po), { tier => 1 },
  'StratIntervalDB::period_of works as StratAge callback');

done_testing;
