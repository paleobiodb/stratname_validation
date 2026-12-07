# Written by Claude, under the guidance of Michael McClennen.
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

# stratc_nos filter: builds a WHERE ... IN (...) clause and binds the values
{
  package FakeDBH;
  sub new { return bless {}, shift }
  sub selectall_arrayref {
    my ($self, $sql, $attrs, @bind) = @_;
    $self->{sql} = $sql; $self->{bind} = \@bind;
    return [];
  }
  package main;
  my $fake = FakeDBH->new;
  StratReader->new(dbh => $fake, stratc_nos => [5, 9, 12]);
  like($fake->{sql}, qr/WHERE stratc_no IN \(\?,\?,\?\)/, 'IN clause built for the right count');
  is_deeply($fake->{bind}, [5, 9, 12], 'stratc_no values bound, not interpolated');

  my $fake2 = FakeDBH->new;
  StratReader->new(dbh => $fake2);
  unlike($fake2->{sql}, qr/WHERE/, 'no stratc_nos given -> no WHERE clause, full table');
  like($fake2->{sql}, qr/\bdoi\b/, 'doi column is selected (2026-10-06)');
}

# stratn_nos filter (2026-11-09, for --web-search-pass): same IN (...)
# mechanics as stratc_nos above, but filtering individual names instead of
# whole concept groups.
{
  my $fake = FakeDBH->new;
  StratReader->new(dbh => $fake, stratn_nos => [101, 202]);
  like($fake->{sql}, qr/WHERE stratn_no IN \(\?,\?\)/, 'IN clause built on stratn_no');
  is_deeply($fake->{bind}, [101, 202], 'stratn_no values bound, not interpolated');

  my $fake2 = FakeDBH->new;
  StratReader->new(dbh => $fake2, stratc_nos => [5], stratn_nos => [101]);
  like($fake2->{sql}, qr/WHERE stratc_no IN \(\?\) AND stratn_no IN \(\?\)/,
    'stratc_nos and stratn_nos AND together when both given');
  is_deeply($fake2->{bind}, [5, 101]);
}

# doi is passed through as-is, not required/validated the way name/rank/cc are
{
  my @rows = (
    { stratn_no => 1, stratc_no => 1, rank => 'Fm', name => 'Foo Formation', cc => 'US',
      early_age => 10, late_age => 5, doi => '10.1000/aaa' },
    { stratn_no => 2, stratc_no => 1, rank => 'Mbr', name => 'Foo Member', cc => 'US',
      early_age => 10, late_age => 5, doi => undef },
  );
  my $r = StratReader->new(rows => \@rows);
  my @got = $r->rows;
  is($got[0]{doi}, '10.1000/aaa', 'doi passed through when present');
  is($got[1]{doi}, undef, 'missing doi does not get the row skipped');
}

# view override (2026-11-21, for the real main run's phase 1 against the
# live strat_names_view instead of the default pinned v1_strat_names_view)
{
  my $fake = FakeDBH->new;
  StratReader->new(dbh => $fake);
  like($fake->{sql}, qr/FROM v1_strat_names_view\b/, 'default view is the pinned snapshot');

  my $fake2 = FakeDBH->new;
  StratReader->new(dbh => $fake2, view => 'strat_names_view');
  like($fake2->{sql}, qr/FROM strat_names_view\b/, 'view override honored');

  eval { StratReader->new(dbh => FakeDBH->new, view => 'x; DROP TABLE foo') };
  like($@, qr/invalid view name/, 'non-identifier view name rejected');
}

# macrostrat_unmatched_groups: whole-group query against strat_ms_matches
# (2026-11-21, the real main run's phase 1 -- see run_pipeline.pl)
{
  package FakeDBH2;
  sub new { return bless {}, shift }
  sub selectall_arrayref {
    my ($self, $sql) = @_;
    $self->{sql} = $sql;
    return [ [10], [20] ];
  }
  package main;
  my $fake = FakeDBH2->new;
  my $got = StratReader::macrostrat_unmatched_groups(dbh => $fake);
  is_deeply($got, [10, 20], 'returns the stratc_no list');
  like($fake->{sql}, qr/strat_ms_matches/, 'joins against strat_ms_matches');
  like($fake->{sql}, qr/FROM v1_strat_names_view\b/, 'default view used');

  my $fake2 = FakeDBH2->new;
  StratReader::macrostrat_unmatched_groups(dbh => $fake2, view => 'strat_names_view');
  like($fake2->{sql}, qr/FROM strat_names_view\b/, 'view override honored');
}

done_testing;
