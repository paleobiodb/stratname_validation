# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratIntervalDB;
use StratStep1b qw(candidate_intervals search_with_interval_retry);

my $db = StratIntervalDB->new(rows => [
  { interval_name => 'Maastrichtian', bottom_age => 72.2, top_age => 66,    scale_no => 1 },
  { interval_name => 'Campanian',     bottom_age => 83.6, top_age => 72.2,  scale_no => 1 },
  { interval_name => 'Cenozoic',      bottom_age => 66,   top_age => 0,     scale_no => 1 },
]);

is_deeply([candidate_intervals($db, 90, 60)], ['Maastrichtian', 'Campanian', 'Cenozoic'],
  'candidate_intervals is the reverse lookup, narrowest first');

# stops at the first candidate that yields hits
my @tried;
my $r = search_with_interval_retry(name => 'Foo Formation', bottom => 90, top => 60, db => $db,
  search => sub { push @tried, $_[0]; $_[0] =~ /Campanian/ ? ('hit1') : () });
is_deeply(\@tried, ['Foo Formation Maastrichtian', 'Foo Formation Campanian'],
  'tries candidates in order, stops once a query returns hits');
is_deeply($r, { hits => ['hit1'], interval => 'Campanian' }, 'returns the hits and winning interval');

# exhausts all candidates -> falls through (empty hits, interval undef)
@tried = ();
$r = search_with_interval_retry(name => 'Foo Formation', bottom => 90, top => 60, db => $db,
  search => sub { push @tried, $_[0]; () });
is(scalar(@tried), 3, 'tried every candidate');
is_deeply($r, { hits => [], interval => undef }, 'nothing found -> fall through to Step 2');

# no candidates at all -> search never called
@tried = ();
$r = search_with_interval_retry(name => 'Foo Formation', bottom => 9000, top => 8000, db => $db,
  search => sub { push @tried, $_[0]; () });
is(scalar(@tried), 0, 'no overlapping intervals -> search not called');
is_deeply($r, { hits => [], interval => undef });

# reusable for a Step 2 misspelling candidate: caller just passes the candidate as `name`
$r = search_with_interval_retry(name => 'Bar Member', bottom => 90, top => 60, db => $db,
  search => sub { $_[0] eq 'Bar Member Maastrichtian' ? ('sibling-hit') : () });
is_deeply($r, { hits => ['sibling-hit'], interval => 'Maastrichtian' },
  'works the same way for a Step 2 candidate spelling');

# skip drops that many leading (narrowest) candidates first -- for a caller
# that already tried the narrowest one itself
@tried = ();
$r = search_with_interval_retry(name => 'Foo Formation', bottom => 90, top => 60, db => $db,
  skip => 1, search => sub { push @tried, $_[0]; () });
is_deeply(\@tried, ['Foo Formation Campanian', 'Foo Formation Cenozoic'],
  'skip=1 drops the narrowest (Maastrichtian), tries the rest');

# max caps how many candidates are tried, applied after skip
@tried = ();
$r = search_with_interval_retry(name => 'Foo Formation', bottom => 90, top => 60, db => $db,
  max => 1, search => sub { push @tried, $_[0]; () });
is_deeply(\@tried, ['Foo Formation Maastrichtian'], 'max=1 caps at a single candidate');

@tried = ();
$r = search_with_interval_retry(name => 'Foo Formation', bottom => 90, top => 60, db => $db,
  skip => 1, max => 1, search => sub { push @tried, $_[0]; () });
is_deeply(\@tried, ['Foo Formation Campanian'], 'skip and max combine: drop the first, cap the rest');

done_testing;
