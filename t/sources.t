# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings; use utf8;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratHTTP; use StratSources qw(s2_search xdd_snippets s2_client);
binmode Test::More->builder->$_, ':utf8' for qw(output failure_output todo_output);

sub slurp { open my $f, '<:raw', "$FindBin::Bin/fixtures/$_[0]" or die "$_[0]: $!"; local $/; <$f> }
sub http_with { my ($file, $urlref) = @_;
  StratHTTP->new(min_interval => 0, transport => sub { $$urlref = $_[0]; { status => 200, content => slurp($file) } }) }

my $url;
my @x = xdd_snippets(http_with('xdd_snippets.json', \$url), "Grès d'Annot");
is(scalar @x, 2, 'two xDD articles');
like($url, qr{^https://xdd\.wisc\.edu/api/snippets\?}, 'xDD endpoint');
like($url, qr/term=Gr%C3%A8s\+d%27Annot\+fossils|term=Gr%C3%A8s%20d%27Annot%20fossils/,
  'term UTF-8 percent-encoded, "fossils" appended');
is($x[0]{source}, 'xdd'); is($x[0]{year}, 2011, 'year from coverDate');
is($x[0]{doi}, '10.1016/j.palaeo.2010.12.011');
like($x[0]{text}, qr/Grès d'Annot Formation is a sand-rich/, 'snippets joined');
is($x[0]{venue}, 'Palaeogeography, Palaeoclimatology, Palaeoecology');
is(scalar(() = xdd_snippets(http_with('xdd_empty.json', \$url), 'zz')), 0, 'empty result');

my @s = s2_search(http_with('s2_search.json', \$url), 'Hell Creek Formation', limit => 2);
is(scalar @s, 2, 'two S2 papers');
like($url, qr/query=%22Hell\+Creek\+Formation%22\+fossils|query=%22Hell%20Creek%20Formation%22%20fossils/,
  'phrase-quoted query, plus "fossils" as a separate unquoted term');
like($url, qr/limit=2/);
is($s[0]{source}, 's2'); is($s[0]{doi}, '10.0000/example.1'); is($s[0]{authors}, 'A. Author; B. Author');
like($s[0]{text}, qr/Maastrichtian/);
is($s[1]{text}, undef, 'null abstract -> undef'); is($s[1]{doi}, undef, 'null externalIds ok');

{ local $ENV{S2_API_KEY} = 'secret'; is(s2_client()->{headers}{'x-api-key'}, 'secret', 'S2 key from env'); }
{ local $ENV{S2_API_KEY}; ok(!exists s2_client()->{headers}{'x-api-key'}, 'no key -> no header'); }

# extra_terms (country name, age interval): appended after "fossils", still
# outside the phrase-quoted name for s2_search.
s2_search(http_with('s2_search.json', \$url), 'Hell Creek Formation',
  extra_terms => ['United States', 'Maastrichtian']);
like($url, qr/query=%22Hell\+Creek\+Formation%22\+fossils\+United\+States\+Maastrichtian
             |query=%22Hell%20Creek%20Formation%22%20fossils%20United%20States%20Maastrichtian/x,
  's2_search appends extra_terms after "fossils"');

xdd_snippets(http_with('xdd_empty.json', \$url), 'Hell Creek Formation',
  extra_terms => ['United States', 'Maastrichtian']);
like($url, qr/term=Hell\+Creek\+Formation\+fossils\+United\+States\+Maastrichtian
             |term=Hell%20Creek%20Formation%20fossils%20United%20States%20Maastrichtian/x,
  'xdd_snippets appends extra_terms after "fossils"');

# no_fossils => 1 omits the standing "fossils" term entirely.
s2_search(http_with('s2_search.json', \$url), 'Hell Creek Formation', no_fossils => 1);
like($url, qr/query=%22Hell\+Creek\+Formation%22(&|$)|query=%22Hell%20Creek%20Formation%22(&|$)/,
  's2_search: no_fossils omits "fossils" (and no trailing space in the query param)');
unlike($url, qr/fossils/, 's2_search: no_fossils really has no "fossils" anywhere');

xdd_snippets(http_with('xdd_empty.json', \$url), 'Hell Creek Formation', no_fossils => 1);
like($url, qr/term=Hell\+Creek\+Formation(&|$)|term=Hell%20Creek%20Formation(&|$)/,
  'xdd_snippets: no_fossils omits "fossils"');
unlike($url, qr/fossils/, 'xdd_snippets: no_fossils really has no "fossils" anywhere');

# no_fossils with extra_terms still present -- just "fossils" itself dropped.
s2_search(http_with('s2_search.json', \$url), 'Hell Creek Formation',
  no_fossils => 1, extra_terms => ['United States']);
unlike($url, qr/fossils/, 'no_fossils drops "fossils" even when extra_terms are also given');
like($url, qr/United/, '...but extra_terms are still appended');

done_testing;
