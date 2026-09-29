# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratIntervalDB;
use StratAgeTool;
use StratOllama;
use StratHTTP;
use StratStep1 qw(judge_hit verify_step1 fetch_hits);

my $db    = StratIntervalDB->new(rows => [
  { interval_name => 'Campanian',     bottom_age => 83.6, top_age => 72.2, scale_no => 1 },
  { interval_name => 'Maastrichtian', bottom_age => 72.2, top_age => 66,   scale_no => 1 },
  { interval_name => 'Cenozoic',      bottom_age => 66,   top_age => 0,    scale_no => 1 },
]);
my $tools = [StratAgeTool::tool_schema()];

sub ollama_with {
  my (@resps) = @_;
  my $c = StratOllama->new(max_tool_rounds => 5, transport => sub {
    my ($url, $json) = @_;
    my $r = shift(@resps) or die "ollama_with: ran out of canned responses\n";
    return { status => 200, content => JSON::PP::encode_json($r) };
  });
  $c->register_tool('lookup_age', sub { StratAgeTool::call_lookup_age($db, $_[0]) });
  return $c;
}
sub toolcall_resp { my ($interval) = @_;
  { message => { role => 'assistant', content => '',
      tool_calls => [{ function => { name => 'lookup_age', arguments => { interval_name => $interval } } }] } } }
sub content_resp { { message => { role => 'assistant', content => $_[0] } } }
sub judgment_resp {
  my (%f) = @_;
  my %d = (sufficient_context => JSON::PP::true, about_this_unit => JSON::PP::true,
            country_match => 'given', country_mentioned => '', rank_stated_in_hit => '', notes => 'ok', %f);
  return content_resp(JSON::PP::encode_json(\%d));
}

my $hit = { source => 's2', title => 'The Foo Formation', venue => 'J. Geol.', year => 2020,
            text => 'The Foo Formation of France, of Campanian age, is a sandstone unit.' };
my %ctx = (name => 'Foo Formation', country_name => 'France', country_terms => ['France', 'French'],
           rank_full => 'Formation', bottom => 90, top => 60);

# judge_hit: tool call resolves the age, then a valid structured judgment
{
  my $o = ollama_with(toolcall_resp('Campanian'), content_resp('Found it, Campanian age.'),
                       judgment_resp(rank_stated_in_hit => 'Formation'));
  my $j = judge_hit($o, $tools, $hit, %ctx);
  ok(!$j->{pipeline_error}, 'no pipeline error') or diag explain $j;
  is($j->{country_match}, 'given');
  is($j->{rank_stated_in_hit}, 'Formation');
  is_deeply($j->{resolved_intervals},
    [{ found => 1, interval_name => 'Campanian', bottom_age => 83.6, top_age => 72.2 }],
    'resolved_intervals carries the tool-authoritative range, not anything the model restates');
}

# judge_hit: malformed judgment gets one corrective retry, then succeeds
{
  my $o = ollama_with(content_resp('no age mentioned here'),
                       content_resp('{"about_this_unit":true}'),   # missing required fields
                       judgment_resp());
  my $j = judge_hit($o, $tools, $hit, %ctx);
  ok(!$j->{pipeline_error}, 'recovers after one corrective retry') or diag explain $j;
  is($j->{country_match}, 'given');
}

# judge_hit: still malformed after the retry -> distinct pipeline_error, not a
# silent real classification
{
  my $o = ollama_with(content_resp('no age mentioned here'),
                       content_resp('not json at all'),
                       content_resp('still not json'));
  my $j = judge_hit($o, $tools, $hit, %ctx);
  ok($j->{pipeline_error}, 'malformed twice -> pipeline_error') or diag explain $j;
}

# verify_step1: no age stated -> neutral (tier undef), still confirms Valid
{
  my $o = ollama_with(content_resp('no age mentioned'), judgment_resp());
  my $r = verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db,
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'valid');
  is($r->{age_tier}, undef, 'no age mentioned -> neutral tier');
  is($r->{age_suspect}, 0);
}

# verify_step1: close age -> tier 1, clean Valid, no Age suspect
{
  my $o = ollama_with(toolcall_resp('Campanian'), content_resp('ok'), judgment_resp());
  my $r = verify_step1(name => 'Foo Formation', bottom => 84, top => 71, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db,
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'valid'); is($r->{age_tier}, 1); is($r->{age_suspect}, 0);
}

# verify_step1: near-miss age -> tier 2, Valid but Age suspect
{
  my $o = ollama_with(toolcall_resp('Campanian'), content_resp('ok'), judgment_resp());
  my $r = verify_step1(name => 'Foo Formation', bottom => 95, top => 71, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db,
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'valid'); is($r->{age_tier}, 2); is($r->{age_suspect}, 1, 'flagged Age suspect');
}

# verify_step1: clearly-different age (tier 3) -> this hit doesn't confirm,
# falls through to unconfirmed when it's the only hit
{
  my $o = ollama_with(toolcall_resp('Campanian'), content_resp('ok'), judgment_resp());
  my $r = verify_step1(name => 'Foo Formation', bottom => 400, top => 380, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db,
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'unconfirmed', 'clearly-different age does not confirm the hit');
}

# verify_step1: country mismatch on hit 1 (collected, doesn't stop the search),
# hit 2 confirms with the given country -> Valid, with the mismatch recorded
{
  my $hit2 = { %$hit, title => 'The Foo Formation (second paper)' };
  my $o = ollama_with(
    content_resp('mentions Germany'), judgment_resp(country_match => 'other', country_mentioned => 'Germany'),
    content_resp('ok'), judgment_resp(),
  );
  my $r = verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit, $hit2],
                        ollama => $o, tools => $tools, db => $db,
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'valid');
  is($r->{hit}{title}, 'The Foo Formation (second paper)', 'stopped at the confirming hit, not the first one');
  is(scalar @{ $r->{country_mismatch} }, 1);
  is($r->{country_mismatch}[0]{country_mentioned}, 'Germany');
}

# verify_step1: strict rank mode (multi-rank row) -- a hit that confirms the
# name/country/age but doesn't explicitly attest THIS rank does not count
{
  my $o = ollama_with(content_resp('ok'), judgment_resp(rank_stated_in_hit => 'Member'));
  my $r = verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db, rank_mode => 'strict',
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'unconfirmed', 'wrong rank in strict mode does not confirm');
  is(scalar @{ $r->{rank_mismatch} }, 1, 'the near-miss is captured for Step 2c, not discarded');
  is($r->{rank_mismatch}[0]{rank_stated_in_hit}, 'Member');
}

# verify_step1: strict rank mode succeeds when the hit states the exact rank
{
  my $o = ollama_with(content_resp('ok'), judgment_resp(rank_stated_in_hit => 'Formation'));
  my $r = verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db, rank_mode => 'strict',
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'valid', 'exact rank match confirms in strict mode');
}

# verify_step1: soft mode surfaces a rank_correction_candidate when the hit
# consistently uses a different rank word -- but doesn't gate Valid on it
{
  my $o = ollama_with(content_resp('ok'), judgment_resp(rank_stated_in_hit => 'Member'));
  my $r = verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db, rank_mode => 'soft',
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'valid');
  is($r->{rank_correction_candidate}, 'Member', 'soft mode surfaces the discrepancy as a candidate');
}

# verify_step1: a pipeline_error hit is skipped (not fatal, not miscounted),
# and the run continues to the next hit
{
  my $hit2 = { %$hit, title => 'second paper' };
  my $o = ollama_with(
    content_resp('x'), content_resp('not json'), content_resp('still not json'),  # hit 1: malformed twice
    content_resp('ok'), judgment_resp(),                                          # hit 2: valid
  );
  my $r = verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit, $hit2],
                        ollama => $o, tools => $tools, db => $db,
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'valid');
  is($r->{hit}{title}, 'second paper', 'pipeline_error hit skipped, second hit still confirms');
  ok($r->{judged}[0]{judgment}{pipeline_error}, 'the skipped hit is logged with its error');
}

# verify_step1: EVERY hit's judgment fails (e.g. a sustained API outage --
# caught live 2026-09-28: the Claude account's credit balance ran out
# mid-run, so every judge_hit call died with zero token usage, and this
# silently became "unconfirmed" -> "Not found" instead of pipeline_error).
# Must die (not return 'unconfirmed'), so the caller's outer eval
# (StratPipeline) turns it into pipeline_error, distinguishable from a
# genuine "every hit was judged and none confirmed" result.
{
  my $hit2 = { %$hit, title => 'second paper' };
  my $o = ollama_with(
    content_resp('x'), content_resp('not json'), content_resp('still not json'),  # hit 1: malformed twice
    content_resp('y'), content_resp('not json'), content_resp('still not json'),  # hit 2: malformed twice
  );
  eval {
    verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit, $hit2],
                  ollama => $o, tools => $tools, db => $db,
                  country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  };
  like($@, qr/every hit's judgment failed/, 'dies rather than returning a silent unconfirmed');
}

# verify_step1: nothing confirms at all -> unconfirmed, empty country_mismatch
{
  my $o = ollama_with(content_resp('unrelated'), judgment_resp(about_this_unit => JSON::PP::false));
  my $r = verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db,
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'unconfirmed');
  is_deeply($r->{country_mismatch}, []);
}

# verify_step1: insufficient context -> hit is skipped, not treated as confirming
{
  my $o = ollama_with(content_resp('just a title'), judgment_resp(sufficient_context => JSON::PP::false));
  my $r = verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db,
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'unconfirmed', 'insufficient-context hit does not confirm');
}

sub s2_returning   { my (@data) = @_; StratHTTP->new(sleep => sub {}, transport => sub {
  { status => 200, content => JSON::PP::encode_json({ data => \@data }) } }) }
sub xdd_returning  { my (@data) = @_; StratHTTP->new(sleep => sub {}, transport => sub {
  { status => 200, content => JSON::PP::encode_json({ success => { data => \@data } }) } }) }
sub down_http { StratHTTP->new(max_retries => 0, sleep => sub {}, transport => sub { { status => 429 } }) }

# fetch_hits: one source failing is tolerated when the OTHER still finds
# real hits -- a single name's search shouldn't abort a 27,000-name batch run
# over a one-source hiccup as long as the result is trustworthy.
{
  my $s2_ok = s2_returning({ title => 'A paper', paperId => 'p1' });
  my @hits;
  eval { @hits = fetch_hits('Foo Formation', $s2_ok, down_http()) };
  is($@, '', 'fetch_hits does not die when only one source fails but hits were still found');
  is(scalar(@hits), 1, 'the surviving source\'s hit is still returned');
  is($hits[0]{source}, 's2');
}

# fetch_hits: a genuine zero-hit result -- BOTH sources ran successfully and
# neither found anything -- is trustworthy and does not die.
{
  my @hits;
  eval { @hits = fetch_hits('Foo Formation', s2_returning(), xdd_returning()) };
  is($@, '', 'fetch_hits does not die on a genuine zero-hit result');
  is(scalar(@hits), 0);
}

# fetch_hits: no hits AND at least one source failed must NOT look like a
# genuine zero-hit result, even if the OTHER source ran fine and just didn't
# find anything -- a failed source might well have had the confirming hit,
# so this isn't trustworthy as "searched and found nothing." Dies, so a
# caller's outer eval (StratPipeline) turns it into pipeline_error rather
# than a silent, wrong "Not found" (the real bug hit live during a sustained
# S2 429 outage, 2026-09-28: caught because it produced empty-result rows
# indistinguishable from real "Not found" classifications).
{
  my @hits;
  eval { @hits = fetch_hits('Foo Formation', down_http(), xdd_returning()) };
  like($@, qr/no hits.*at least one search source failed/,
    'fetch_hits dies on empty results with one source down, even though the other ran clean');
}

# fetch_hits: BOTH sources failing (and therefore no hits) is the other case
# that must not look like a genuine zero-hit result.
{
  my @hits;
  eval { @hits = fetch_hits('Foo Formation', down_http(), down_http()) };
  like($@, qr/no hits.*at least one search source failed/, 'fetch_hits dies when every source fails');
}

# fetch_hits: logs exactly one line per call (S2 and xDD are always queried
# with the identical term here, so one line covers both queries), recording
# stratn_no, the row's given name, and the actual search term used.
{
  my $captured = '';
  {
    open(local *STDERR, '>', \$captured) or die "can't redirect STDERR: $!";
    fetch_hits('Hell Creek Formation Maastrichtian', s2_returning(), xdd_returning(),
      stratn_no => 42, given_name => 'Hell Creek Formation');
  }
  my @lines = grep { /^QUERY/ } split /\n/, $captured;
  is(scalar(@lines), 1, 'exactly one QUERY log line per fetch_hits call');
  like($lines[0], qr/stratn_no=42/, 'log line records stratn_no');
  like($lines[0], qr/name="Hell Creek Formation"/, 'log line records the given name');
  like($lines[0], qr/terms="Hell Creek Formation Maastrichtian"/, 'log line records the actual search term');
}

# fetch_hits: stratn_no/given_name are optional -- falls back to '' / the
# term itself, so a direct call (e.g. from a test) doesn't need to supply them.
{
  my $captured = '';
  {
    open(local *STDERR, '>', \$captured) or die "can't redirect STDERR: $!";
    fetch_hits('Foo Formation', s2_returning(), xdd_returning());
  }
  like($captured, qr/QUERY stratn_no= name="Foo Formation" terms="Foo Formation"/,
    'missing stratn_no/given_name default to blank/the term itself');
}

# fetch_hits: extra_terms (country name, age interval) are passed through to
# BOTH sources and appear in the log line, space-joined after the base term.
{
  my ($s2_url, $xdd_url);
  my $s2 = StratHTTP->new(sleep => sub {}, transport => sub { $s2_url = $_[0];
    { status => 200, content => JSON::PP::encode_json({ data => [] }) } });
  my $xdd = StratHTTP->new(sleep => sub {}, transport => sub { $xdd_url = $_[0];
    { status => 200, content => JSON::PP::encode_json({ success => { data => [] } }) } });
  my $captured = '';
  {
    open(local *STDERR, '>', \$captured) or die "can't redirect STDERR: $!";
    fetch_hits('Hell Creek Formation', $s2, $xdd, extra_terms => ['United States', 'Maastrichtian']);
  }
  like($captured, qr/terms="Hell Creek Formation United States Maastrichtian"/,
    'log line includes extra_terms after the base term');
  like($s2_url, qr/fossils.*United\+States.*Maastrichtian|fossils.*United%20States.*Maastrichtian/,
    'extra_terms reach the real s2_search call');
  like($xdd_url, qr/fossils.*United\+States.*Maastrichtian|fossils.*United%20States.*Maastrichtian/,
    'extra_terms reach the real xdd_snippets call');
}

done_testing;
