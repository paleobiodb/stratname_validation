use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratIntervalDB;
use StratAgeTool;
use StratOllama;
use StratStep1 qw(judge_hit verify_step1);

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

done_testing;
