# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratHTTP;
use StratOllama;
use StratWebSearch qw(web_search_query process_not_found);

sub slurp { open my $f, '<:raw', "$FindBin::Bin/fixtures/$_[0]" or die "$_[0]: $!"; local $/; <$f> }
sub http_with { my ($file, $urlref) = @_;
  StratHTTP->new(min_interval => 0, transport => sub { $$urlref = $_[0]; { status => 200, content => slurp($file) } }) }
sub http_dies { StratHTTP->new(min_interval => 0, sleep => sub {}, transport => sub { die "transport down\n" }) }

sub ollama_with {
  my (@resps) = @_;
  return StratOllama->new(transport => sub {
    my $r = shift(@resps) or die "ollama_with: ran out of canned responses\n";
    return { status => 200, content => JSON::PP::encode_json($r) };
  });
}
sub ollama_dies { StratOllama->new(transport => sub { die "should never be called\n" }) }
sub content_resp { { message => { role => 'assistant', content => $_[0] } } }
sub judgment_resp {
  my (%f) = @_;
  my %d = (sufficient_context => JSON::PP::true, about_this_unit => JSON::PP::true,
            country_match => 'given', country_mentioned => '', rank_stated_in_hit => '', notes => 'ok', %f);
  return content_resp(JSON::PP->new->encode(\%d));
}

# --- web_search_query ---------------------------------------------------------
is(web_search_query(name => 'Hodimont Formation', country_name => 'Belgium'),
  '"Hodimont Formation" geology of Belgium', 'phrase-quotes the name, matches the user\'s own manual queries');

my %ctx = (name => 'Hodimont', rank_full => 'Formation', country_name => 'Belgium',
           country_terms => ['Belgium', 'Belgian'], bottom => 370, top => 360,
           stratn_no => 1, tools => []);

# --- process_not_found: a confirming hit -> 'valid' --------------------------
{
  my $o = ollama_with(content_resp('about the Hodimont Formation, no age stated'), judgment_resp());
  my $r = process_not_found(%ctx, http => http_with('brave_search.json', \my $url), ollama => $o);
  is($r->{status}, 'valid') or diag explain $r;
  like($url, qr/%22Hodimont%20Formation%22|%22Hodimont\+Formation%22/, 'query is the rank-included search form');
  like($url, qr/geology/, 'query includes the "geology of <country>" context');
}

# --- process_not_found: Brave returns nothing -> 'unconfirmed', no LLM call --
{
  my $r = process_not_found(%ctx, http => http_with('brave_empty.json', \my $url), ollama => ollama_dies());
  is($r->{status}, 'unconfirmed');
  is_deeply($r->{judged}, [], 'no hits -> no judging attempted at all');
}

# --- process_not_found: Brave transport fails -> 'unconfirmed', not a die ----
# (a last-resort bonus pass over an already-"Not found" name: a transient
# failure here must not crash the whole --web-search-pass run, and must not
# be mistaken for a genuine zero-result search either way -- both collapse
# to the same harmless 'unconfirmed' outcome from this module's own point of
# view, leaving the row's classification exactly as it was.)
{
  my $r = process_not_found(%ctx, http => http_dies(), ollama => ollama_dies());
  is($r->{status}, 'unconfirmed');
}

# --- process_not_found always runs in rank_mode 'soft', never 'strict' ------
# (this pass has no group-wide bookkeeping to determine strict mode the way
# the main pipeline does -- see the module doc comment). Proven here: a hit
# that confirms the unit but states a DIFFERENT rank than given still comes
# back 'valid' with a rank_correction_candidate, which strict mode would
# instead have rejected outright (rank_full is 'Formation' above).
{
  my $o = ollama_with(content_resp('about the Hodimont Formation, no age stated'),
                       judgment_resp(rank_stated_in_hit => 'Member'));
  my $r = process_not_found(%ctx, http => http_with('brave_search.json', \my $url), ollama => $o);
  is($r->{status}, 'valid', 'soft mode: a differing stated rank does not disqualify the confirmation');
  is($r->{rank_correction_candidate}, 'Member');
}

done_testing;
