use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratReader;

my @rows = (
  { stratn_no => 1, stratc_no => 1, rank => 'Fm', name => 'Foo Formation', cc => 'US', early_age => 10, late_age => 5 },
  { stratn_no => 2, stratc_no => 1, rank => 'Mbr', name => 'Foo Member', cc => 'US', early_age => 10, late_age => 5 },
  { stratn_no => 3, stratc_no => 2, rank => 'Fm', name => undef, cc => 'FR', early_age => 10, late_age => 5 },  # bad row
  { stratn_no => 4, stratc_no => 2, rank => 'Fm', name => 'Bar Formation', cc => '', early_age => 10, late_age => 5 },  # bad row
  { stratn_no => 5, stratc_no => 3, rank => 'Fm', name => 'Baz Formation', cc => 'DE', early_age => 10, late_age => 5 },
);

my @warnings;
local $SIG{__WARN__} = sub { push @warnings, $_[0] };
my $r = StratReader->new(rows => \@rows);
my @got = $r->rows;
is(scalar @got, 3, 'bad rows (missing name/cc) skipped');
is_deeply([ map { $_->{stratn_no} } @got ], [1, 2, 5], 'good rows kept, in order');
is(scalar @warnings, 2, 'one warning per skipped row');
like($warnings[0], qr/stratn_no=3/);
like($warnings[1], qr/stratn_no=4/);

done_testing;
