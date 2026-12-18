# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings; use utf8;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratHTTP;
use StratOllama;
use StratGeolex qw(geolex_search_url parse_results fold_name geolex_hits process_geolex);

sub slurp { open my $f, '<:raw', "$FindBin::Bin/fixtures/$_[0]" or die "$_[0]: $!"; local $/; <$f> }
# search URL -> results fixture, anything else -> detail fixture; records every URL fetched
sub http_geolex { my ($urls) = @_;
  StratHTTP->new(min_interval => 0, sleep => sub {}, transport => sub {
    push @$urls, $_[0];
    { status => 200, content => slurp($_[0] =~ m{/general\.php} ? 'geolex_results.html' : 'geolex_detail.html') } }) }
sub http_empty { StratHTTP->new(min_interval => 0, transport => sub { { status => 200, content => '<html><body></body></html>' } }) }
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

# --- URL building / name folding -------------------------------------------
like(geolex_search_url('Kök Tash'), qr{^https://geolex\.org/general\.php\?search=K%C3%B6k%20Tash&searchtype=Period&.*filterregion%5B%5D=All$},
  'search URL carries every form field Geolex.org expects, name percent-encoded');
is(fold_name('Majiagou Fm'), 'majiagou', 'rank word dropped');
is(fold_name('Köktash Formation'), fold_name('Koktash'), 'diacritics and rank words folded away');
is(fold_name('Abashevo Suite'), 'abashevo');

# --- parse_results -----------------------------------------------------------
my @r = parse_results(slurp('geolex_results.html'));
is(scalar @r, 2, "Macrostrat skipped; same unit in a second province deduped by region+url; Majiagou Fm and Majiagoukou Fm remain");
is_deeply([map { $_->{region} } @r], ["China", "China"]);
is($r[0]{name}, 'Majiagou Fm'); is($r[0]{province}, 'Hebei'); is($r[0]{period}, 'Ordovician');
is($r[0]{url}, 'https://chinalex.geolex.org/displayInfo.php?formation=Majiagou%20Fm', 'raw space in href encoded');
is($r[1]{name}, "Majiagoukou Fm");
is_deeply([parse_results('<html></html>')], [], 'no results -> empty');

# --- geolex_hits ---------------------------------------------------------------
{
  my @urls; my @h = geolex_hits(http_geolex(\@urls), 'Majiagou');
  is(scalar @h, 1, 'only exact-name matches followed up (Majiagoukou skipped), same unit in two provinces fetched once');
  is(scalar(grep { /displayInfo/ } @urls), 1, 'one detail page fetched');
  is($h[0]{source}, 'geolex');
  like($h[0]{title}, qr/Majiagou Fm \(Geolex\.org: China, Hebei\)/);
  like($h[0]{text}, qr/^Region: China\. Province: Hebei\. Period: Ordovician\. Majiagou Fm Period: Ordovician Age Interval: Middle Ordovician/,
    'region/province/period prefixed; detail text cleaned of tags/entities, trimmed to the unit name');
  unlike($h[0]{text}, qr/var x = 1|<h3>/, 'script/markup stripped');
  is($h[0]{url}, 'https://chinalex.geolex.org/displayInfo.php?formation=Majiagou%20Fm');
  is_deeply([geolex_hits(http_geolex([]), 'Nothing Like It')], [], 'no matching name -> no hits, no detail fetch');
}

# --- process_geolex ---------------------------------------------------------------
my %ctx = (name => 'Majiagou', rank_full => 'Formation', country_name => 'China',
           country_terms => ['China', 'Chinese'], bottom => 470, top => 458, stratn_no => 1, tools => []);
{
  my $o = ollama_with(content_resp('Middle Ordovician, no tool needed'), judgment_resp());
  my $r = process_geolex(%ctx, http => http_geolex([]), ollama => $o);
  is($r->{status}, 'valid') or diag explain $r;
  is($r->{hit}{source}, 'geolex', 'the citation is the Geolex.org detail page');
}
{
  my $r = process_geolex(%ctx, http => http_empty(), ollama => ollama_dies());
  is($r->{status}, 'unconfirmed'); is_deeply($r->{judged}, [], 'no results -> no LLM call');
}
{
  my $r = process_geolex(%ctx, http => http_dies(), ollama => ollama_dies());
  is($r->{status}, 'unconfirmed', 'a failed Geolex.org request leaves the row alone, never dies');
}

done_testing;
