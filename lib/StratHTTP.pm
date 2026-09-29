package StratHTTP;
# Written by Claude, under the guidance of Michael McClennen.
# Rate-limited JSON GET client with exponential backoff. One instance per remote
# service, so each service gets its own pacing (plan Section 4: >=1 s between calls).
# Transport, sleep and clock are injectable so tests never touch the network.
use strict; use warnings;
use HTTP::Tiny; use JSON::PP; use Time::HiRes ();
use Exporter 'import';
our @EXPORT_OK = ();

# new(min_interval => 1, max_retries => 5, base_delay => 2, max_delay => 120,
#     headers => {...}, transport => sub ($url, \%headers) -> {status, content, reason},
#     sleep => sub, clock => sub)
sub new {
  my ($class, %o) = @_;
  my $ua = HTTP::Tiny->new(agent => 'strat-verify/0.1', timeout => 60);
  my $self = bless {
    min_interval => 1, max_retries => 5, base_delay => 2, max_delay => 120,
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

# GET $url; returns decoded JSON. Retries (with backoff) on 429, 5xx and transport
# errors (status 599). Dies on other failures or when retries are exhausted.
sub get_json {
  my ($self, $url) = @_;
  my $delay = $self->{base_delay};
  for my $attempt (0 .. $self->{max_retries}) {
    $self->_pace;
    my $r = $self->{transport}->($url, $self->{headers});
    $self->{last_request} = $self->{clock}->();
    my $st = $r->{status} // 599;
    if ($st == 200) {
      my $data = eval { JSON::PP->new->utf8->decode($r->{content}) };
      die "bad JSON from $url: $@" unless defined $data;
      return $data;
    }
    my $retryable = $st == 429 || $st == 599 || $st >= 500;
    die "HTTP $st from $url: " . ($r->{reason} // '') . "\n" unless $retryable;
    die "giving up on $url after " . ($attempt + 1) . " attempts (last HTTP $st)\n"
      if $attempt == $self->{max_retries};
    $self->{sleep}->($delay);
    $delay = $delay * 2; $delay = $self->{max_delay} if $delay > $self->{max_delay};
  }
}

1;
