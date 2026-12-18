package StratHTTP;
# Written by Claude, under the guidance of Michael McClennen.
# Rate-limited JSON GET client with exponential backoff. One instance per remote
# service, so each service gets its own pacing (plan Section 4: >=1 s between calls).
# Transport, sleep and clock are injectable so tests never touch the network.
# `hard_timeout` (2026-10-06) is a second, independent deadline via `alarm()`
# around each transport call -- see _call_transport below for why HTTP::Tiny's
# own `timeout` option isn't a reliable enough backstop on its own.
use strict; use warnings;
use HTTP::Tiny; use JSON::PP; use Time::HiRes ();
use Exporter 'import';
our @EXPORT_OK = ();

# new(min_interval => 1, max_retries => 5, base_delay => 2, max_delay => 120,
#     hard_timeout => 65, headers => {...},
#     transport => sub ($url, \%headers) -> {status, content, reason},
#     sleep => sub, clock => sub)
sub new {
  my ($class, %o) = @_;
  my $ua = HTTP::Tiny->new(agent => 'strat-verify/0.1', timeout => 60);
  my $self = bless {
    min_interval => 1, max_retries => 5, base_delay => 2, max_delay => 120,
    hard_timeout => 65,
    headers      => {},
    transport    => sub { my ($u, $h) = @_; $ua->get($u, { headers => $h }) },
    sleep        => sub { Time::HiRes::sleep($_[0]) },
    clock        => sub { Time::HiRes::time() },
    last_request => undef,
    %o,
  }, $class;
  return $self;
}

sub _pace {
  my ($self) = @_;
  return unless defined $self->{last_request};
  my $wait = $self->{min_interval} - ($self->{clock}->() - $self->{last_request});
  $self->{sleep}->($wait) if $wait > 0;
}

# _call_transport($url) -> the transport's response hashref, or a synthetic
# { status => 599, reason => ... } if it took longer than $hard_timeout to
# return at all. HTTP::Tiny's own `timeout` option (60s, set in `new` above)
# is NOT a reliable backstop for every real hang: confirmed live 2026-10-06
# against a genuine xDD server-side bug (a `doi` param combined with a
# multi-word `term` makes xDD's server accept the connection and then never
# respond at all, not even slowly) -- a bare `HTTP::Tiny->new(timeout=>10)
# ->get(...)` against that exact URL still hadn't returned after 30 real
# seconds. Wrapping the transport call in a real `alarm()` deadline is a
# second, independent line of defense that doesn't rely on HTTP::Tiny (or
# whatever's injected as `transport`) honoring its own timeout correctly --
# this is what actually bounds a hang like that one. Scoped to just the
# transport call (not `_pace`'s own sleep, and not the backoff sleep between
# attempts below), so it can't fire during an intentional, expected wait.
sub _call_transport {
  my ($self, $url) = @_;
  my $r = eval {
    local $SIG{ALRM} = sub { die "StratHTTP: hard timeout ($self->{hard_timeout}s) exceeded\n" };
    alarm($self->{hard_timeout});
    my $resp = $self->{transport}->($url, $self->{headers});
    alarm(0);
    $resp;
  };
  if (my $err = $@) {
    alarm(0);   # belt-and-suspenders: clear any alarm left pending by a transport that died its own way
    return { status => 599, reason => $err };
  }
  return $r;
}

# GET $url; returns decoded JSON. Retries (with backoff) on 429, 5xx and transport
# errors (status 599). Dies on other failures or when retries are exhausted.
sub get_json {
  my ($self, $url) = @_;
  my $content = $self->get_text($url);
  my $data = eval { JSON::PP->new->utf8->decode($content) };
  die "bad JSON from $url: $@" unless defined $data;
  return $data;
}

# GET $url; returns the raw response bytes (for HTML pages -- the Geolex.org
# pass), with the same pacing, retry and backoff behavior as get_json.
sub get_text {
  my ($self, $url) = @_;
  my $delay = $self->{base_delay};
  for my $attempt (0 .. $self->{max_retries}) {
    $self->_pace;
    my $r = $self->_call_transport($url);
    $self->{last_request} = $self->{clock}->();
    my $st = $r->{status} // 599;
    return $r->{content} if $st == 200;
    my $retryable = $st == 429 || $st == 599 || $st >= 500;
    die "HTTP $st from $url: " . ($r->{reason} // '') . "\n" unless $retryable;
    die "giving up on $url after " . ($attempt + 1) . " attempts (last HTTP $st)\n"
      if $attempt == $self->{max_retries};
    $self->{sleep}->($delay);
    $delay = $delay * 2; $delay = $self->{max_delay} if $delay > $self->{max_delay};
  }
}

1;
