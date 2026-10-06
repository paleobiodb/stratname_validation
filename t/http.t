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

# hard_timeout: a transport call that never returns at all is still bounded
# and treated as a retryable (599) failure -- the real-world motivation
# (2026-10-06): HTTP::Tiny's own `timeout` option was confirmed live to NOT
# reliably bound a genuine server-side hang (a real xDD API bug: `doi` +
# a multi-word `term` makes their server accept the connection and never
# respond at all), so this is a second, independent deadline via `alarm()`
# around the transport call itself, not relying on the transport to honor
# its own timeout correctly.
{
  @slept = ();
  ($c, $calls) = client([{status=>599,reason=>'should never be reached'}], min_interval => 0,
    max_retries => 0, hard_timeout => 1);
  # Override the transport AFTER construction so it actually sleeps past the
  # hard_timeout for real (the fake sleep/clock above don't advance real
  # wall-clock time, which is what alarm() measures).
  $c->{transport} = sub { select(undef, undef, undef, 5); return { status => 200, content => '{}' } };
  my $t0 = time;
  eval { $c->get_json('u') };
  my $elapsed = time - $t0;
  like($@, qr/giving up.*HTTP 599/, 'a hung transport call is still bounded and dies as a retryable failure');
  ok($elapsed < 4, "didn't actually wait for the hung call to return (took ${elapsed}s)")
    or diag "elapsed=$elapsed";
}

done_testing;
