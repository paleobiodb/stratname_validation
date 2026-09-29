# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratHTTP;

my $now = 1000; my @slept;
my %fake = (sleep => sub { push @slept, $_[0]; $now += $_[0] }, clock => sub { $now });
sub client {
  my ($responses, %o) = @_; my @calls;
  my $c = StratHTTP->new(%fake, %o, transport => sub { push @calls, $_[0]; $now += 0.1; shift(@$responses) });
  return ($c, \@calls);
}
sub ok200 { { status => 200, content => $_[0] // '{"a":1}' } }

# pacing: second call waits so calls are >= 1 s apart
@slept = ();
my ($c, $calls) = client([ok200(), ok200()]);
$c->get_json('u1'); $c->get_json('u2');
is(scalar(@slept), 1, 'one pacing sleep');
ok(abs($slept[0] - 1) < 1e-6, "waits full interval measured from end of previous response ($slept[0])");

# backoff on 429 then success; delays double
@slept = ();
($c, $calls) = client([{status=>429}, {status=>503}, {status=>599}, ok200()], min_interval => 0);
is_deeply($c->get_json('u'), { a => 1 }, 'succeeds after retries');
is(scalar(@$calls), 4, '4 attempts');
is_deeply(\@slept, [2, 4, 8], 'exponential backoff');

# max_delay cap
@slept = ();
($c) = client([({status=>429}) x 4, ok200()], min_interval => 0, base_delay => 50, max_delay => 120);
$c->get_json('u');
is_deeply(\@slept, [50, 100, 120, 120], 'delay capped');

# non-retryable
($c, $calls) = client([{status=>404, reason=>'Not Found'}], min_interval => 0);
eval { $c->get_json('u') }; like($@, qr/HTTP 404/, '404 dies immediately'); is(scalar(@$calls), 1);

# exhausted
($c, $calls) = client([({status=>429}) x 10], min_interval => 0, max_retries => 2);
eval { $c->get_json('u') }; like($@, qr/giving up.*3 attempts/, 'gives up'); is(scalar(@$calls), 3);

# bad JSON
($c) = client([ok200('not json')], min_interval => 0);
eval { $c->get_json('u') }; like($@, qr/bad JSON/, 'bad JSON dies');

# headers passed to transport
my $seen; $c = StratHTTP->new(%fake, headers => {'x-api-key' => 'k'}, transport => sub { $seen = $_[1]; ok200() });
$c->get_json('u'); is($seen->{'x-api-key'}, 'k', 'headers forwarded');
done_testing;
