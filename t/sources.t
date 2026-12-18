# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings; use utf8;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratHTTP; use StratSources qw(s2_search xdd_snippets s2_client brave_search brave_client);
binmode Test::More->builder->$_, ':utf8' for qw(output failure_output todo_output);

sub slurp { open my $f, '<:raw', "$FindBin::Bin/fixtures/$_[0]" or die "$_[0]: $!"; local $/; <$f> }
sub http_with { my ($file, $urlref) = @_;
  StratHTTP->new(min_interval => 0, transport => sub { $$urlref = $_[0]; { status => 200, content => slurp($file) } }) }

my $url;
my @x = xdd_snippets(http_with('xdd_snippets.json', \$url), "Grès d'Annot");
is(scalar @x, 2, 'two xDD articles');
like($url, qr{^https://xdd\.wisc\.edu/api/snippets\?}, 'xDD endpoint');
like($url, qr/term=Gr%C3%A8s%2Cd%27Annot/, 'term UTF-8 percent-encoded, words comma-separated (2026-10-06)');
is($x[0]{source}, 'xdd'); is($x[0]{year}, 2011, 'year from coverDate');
is($x[0]{doi}, '10.1016/j.palaeo.2010.12.011');
like($x[0]{text}, qr/Grès d'Annot Formation is a sand-rich/, 'snippets joined');
is($x[0]{venue}, 'Palaeogeography, Palaeoclimatology, Palaeoecology');
is(scalar(() = xdd_snippets(http_with('xdd_empty.json', \$url), 'zz')), 0, 'empty result');

my @s = s2_search(http_with('s2_search.json', \$url), 'Hell Creek Formation', limit => 2);
is(scalar @s, 2, 'two S2 papers');
like($url, qr/query=%22Hell\+Creek\+Formation%22|query=%22Hell%20Creek%20Formation%22/, 'phrase-quoted query');
like($url, qr/limit=2/);
is($s[0]{source}, 's2'); is($s[0]{doi}, '10.0000/example.1'); is($s[0]{authors}, 'A. Author; B. Author');
like($s[0]{text}, qr/Maastrichtian/);
is($s[1]{text}, undef, 'null abstract -> undef'); is($s[1]{doi}, undef, 'null externalIds ok');

{ local $ENV{S2_API_KEY} = 'secret'; is(s2_client()->{headers}{'x-api-key'}, 'secret', 'S2 key from env'); }
{ local $ENV{S2_API_KEY}; ok(!exists s2_client()->{headers}{'x-api-key'}, 'no key -> no header'); }

# extra_terms (country name, age interval): appended as separate, unquoted
# terms outside the phrase-quoted name for s2_search.
s2_search(http_with('s2_search.json', \$url), 'Hell Creek Formation',
  extra_terms => ['United States', 'Maastrichtian']);
like($url, qr/query=%22Hell\+Creek\+Formation%22\+United\+States\+Maastrichtian
             |query=%22Hell%20Creek%20Formation%22%20United%20States%20Maastrichtian/x,
  's2_search appends extra_terms');
unlike($url, qr/fossils/i, 'no standing "fossils" term is added (removed 2026-10-06)');

# xdd_snippets joins every word -- from the name AND from extra_terms --
# with commas, never spaces/plus signs (2026-10-06 user finding: a real xDD
# server bug where `doi` + a space/plus-separated multi-word `term` hangs
# the server forever; comma-separating avoids it and works with or without
# `doi`). Confirmed live outside this test suite with plain `curl`.
xdd_snippets(http_with('xdd_empty.json', \$url), 'Hell Creek Formation',
  extra_terms => ['United States', 'Maastrichtian']);
like($url, qr/term=Hell%2CCreek%2CFormation%2CUnited%2CStates%2CMaastrichtian/,
  'xdd_snippets appends extra_terms, every word comma-separated');
unlike($url, qr/fossils/i, 'no standing "fossils" term is added (removed 2026-10-06)');

# no extra_terms at all -> the bare phrase/term, no trailing space.
s2_search(http_with('s2_search.json', \$url), 'Hell Creek Formation');
like($url, qr/query=%22Hell\+Creek\+Formation%22(&|$)|query=%22Hell%20Creek%20Formation%22(&|$)/,
  's2_search: no extra_terms -> bare phrase, no trailing space in the query param');

xdd_snippets(http_with('xdd_empty.json', \$url), 'Hell Creek Formation');
like($url, qr/term=Hell%2CCreek%2CFormation(&|$)/,
  'xdd_snippets: no extra_terms -> bare term, still comma-separated internally');

# doi (2026-10-06): xDD-only, restricts results to the given comma-separated
# DOI list via xDD's own `doi` parameter.
xdd_snippets(http_with('xdd_empty.json', \$url), 'Hell Creek Formation',
  doi => '10.1000/aaa,10.1000/bbb');
like($url, qr/doi=10\.1000%2Faaa%2C10\.1000%2Fbbb/, 'doi param passed through, comma-separated');

xdd_snippets(http_with('xdd_empty.json', \$url), 'Hell Creek Formation');
unlike($url, qr/doi=/, 'no doi given -> no doi param at all');

# --- brave_search (2026-11-09) -----------------------------------------------
# Fixture is a trimmed real capture (3 results, incl. one from mindat.org --
# confirmed live to slip through the -site: operator once -- to exercise the
# post-hoc domain filter too).
{
  my @b = brave_search(http_with('brave_search.json', \$url), '"Hodimont Formation" geology of Belgium');
  is(scalar @b, 2, 'mindat.org result filtered out even though it was in the raw response');
  is($b[0]{source}, 'brave');
  like($b[0]{title}, qr/Upper Devonian lithostratigraphy/);
  like($b[0]{text}, qr/Hodimont/, 'description used as text');
  is($b[0]{url}, 'https://popups.uliege.be/1374-8505/index.php?id=7219');
  is($b[0]{authors}, undef, 'no bibliographic metadata from a web search result');
  is($b[0]{venue}, undef); is($b[0]{year}, undef); is($b[0]{doi}, undef);

  like($url, qr/-site%3Apaleobiodb\.org/, 'excludes paleobiodb.org via -site: operator');
  like($url, qr/-site%3Amacrostrat\.org/, 'excludes macrostrat.org via -site: operator');
  like($url, qr/-site%3Amindat\.org/, 'excludes mindat.org via -site: operator');
  like($url, qr/-site%3Awikipedia\.org/, 'excludes wikipedia.org via -site: operator');
  like($url, qr/-site%3Awikiwand\.com/, 'excludes wikiwand.com via -site: operator');
  like($url, qr{^https://api\.search\.brave\.com/res/v1/web/search\?}, 'Brave endpoint');

  is(scalar(() = brave_search(http_with('brave_empty.json', \$url), '"Hendrik Group" geology of the Netherlands')),
    0, 'no "web" key at all in a real zero-result response -> empty list, not a crash');
}

{ local $ENV{BRAVE_API_KEY} = 'secret';
  is(brave_client()->{headers}{'X-Subscription-Token'}, 'secret', 'Brave key from env'); }
{ local $ENV{BRAVE_API_KEY};
  ok(!exists brave_client()->{headers}{'X-Subscription-Token'}, 'no key -> no header'); }

done_testing;
