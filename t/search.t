# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratHTTP;
use StratIntervalDB;
use StratSearch qw(hits_for_candidate);

# A db with two intervals both overlapping a given 68-66 Ma range: Maastrichtian
# (72.2-66, narrower span) and Late Cretaceous (100-66, broader span) --
# candidate_intervals returns Maastrichtian first (narrowest), Late Cretaceous
# second, so the Step 1b sweep's first retry (redundant with the ladder's own
# narrowest-interval attempt) is Maastrichtian, and its second is the one that
# actually differs.
sub db { StratIntervalDB->new(rows => [
  { interval_name => 'Maastrichtian',   bottom_age => 72.2, top_age => 66, scale_no => 1 },
  { interval_name => 'Late Cretaceous', bottom_age => 100,  top_age => 66, scale_no => 1 },
]) }

sub s2_json  { JSON::PP::encode_json({ data => [ { title => 'The Hell Creek Formation', paperId => 'p1' } ] }) }
sub s2_empty { JSON::PP::encode_json({ data => [] }) }
sub always_empty_xdd { StratHTTP->new(sleep => sub {}, transport => sub {
  { status => 200, content => JSON::PP::encode_json({ success => { data => [] } }) } }) }

# --- full query (name + country + narrowest interval + fossils) succeeds first try ---
{
  my @urls;
  my $s2 = StratHTTP->new(sleep => sub {}, transport => sub {
    push @urls, $_[0];
    { status => 200, content => (index($_[0], 'United') >= 0 && index($_[0], 'Maastrichtian') >= 0)
        ? s2_json() : s2_empty() } });
  my @hits = hits_for_candidate('Hell Creek Formation', s2_http => $s2, xdd_http => always_empty_xdd(),
    bottom => 68, top => 66, db => db(), country_name => 'United States');
  is(scalar(@hits), 1, 'full enriched query finds the hit on the first try');
  is(scalar(@urls), 1, 'only one s2 query was needed');
}

# --- full query empty, drops back to bare name+fossils and succeeds ---
{
  my @urls;
  my $s2 = StratHTTP->new(sleep => sub {}, transport => sub {
    push @urls, $_[0];
    { status => 200, content => (index($_[0], 'United') >= 0) ? s2_empty() : s2_json() } });
  my @hits = hits_for_candidate('Hell Creek Formation', s2_http => $s2, xdd_http => always_empty_xdd(),
    bottom => 68, top => 66, db => db(), country_name => 'United States');
  is(scalar(@hits), 1, 'drops back to the bare query and still finds the hit');
  is(scalar(@urls), 2, 'tried the enriched query, then the bare one');
  unlike($urls[1], qr/United/, 'the bare fallback query has no country term');
}

# --- full and bare both empty -> falls through to Step 1b's broader interval sweep ---
{
  my @urls;
  my $s2 = StratHTTP->new(sleep => sub {}, transport => sub {
    push @urls, $_[0];
    { status => 200, content => (index($_[0], 'Late') >= 0) ? s2_json() : s2_empty() } });
  my @hits = hits_for_candidate('Hell Creek Formation', s2_http => $s2, xdd_http => always_empty_xdd(),
    bottom => 68, top => 66, db => db(), country_name => 'United States');
  is(scalar(@hits), 1, 'falls through to the Step 1b sweep over other candidate intervals');
  is(scalar(@urls), 4, 'enriched, bare, Step 1b\'s redundant Maastrichtian retry, then Late Cretaceous');
}

# --- no country_name/db given -- no extra terms, no ladder, just the bare query ---
{
  my @urls;
  my $s2 = StratHTTP->new(sleep => sub {}, transport => sub { push @urls, $_[0]; { status => 200, content => s2_json() } });
  my @hits = hits_for_candidate('Hell Creek Formation', s2_http => $s2, xdd_http => always_empty_xdd());
  is(scalar(@hits), 1);
  is(scalar(@urls), 1, 'no country/age context -> a single bare query, no ladder to fall back through');
}

done_testing;
