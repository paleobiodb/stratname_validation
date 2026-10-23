# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratOllama;
use StratWrongCountry qw(cross_border_rescue judge_wrong_country_hit determine_wrong_country
                          are_geological_neighbors);

sub ollama_with {
  my (@resps) = @_;
  return StratOllama->new(transport => sub {
    my ($url, $json) = @_;
    my $r = shift(@resps) or die "ollama_with: ran out of canned responses\n";
    return { status => 200, content => JSON::PP::encode_json($r) };
  });
}
sub content_resp { { message => { role => 'assistant', content => $_[0] } } }
sub same_unit_resp { my (%f) = @_;
  content_resp(JSON::PP::encode_json({ same_unit => JSON::PP::true, reasoning => 'x', %f })) }

my $hit = { title => 'The Foo Formation of Bavaria', venue => 'v', year => 2020 };

# --- cross_border_rescue -----------------------------------------------------
{
  my @mismatch = ({ country_mentioned => 'Germany', hit => $hit });
  is(cross_border_rescue(\@mismatch, ['DE']), 'DE', 'matches sibling country by name');
  is(cross_border_rescue(\@mismatch, ['FR']), undef, 'no sibling matches');
  is(cross_border_rescue(\@mismatch, []), undef, 'no siblings at all');
  @mismatch = ({ country_mentioned => 'Bavaria, Germany', hit => $hit });
  is(cross_border_rescue(\@mismatch, ['DE']), 'DE', 'lenient substring match');
}

# --- judge_wrong_country_hit --------------------------------------------------
{
  my $m = { country_mentioned => 'Germany', hit => $hit, age_tier => 1, rank_stated_in_hit => 'Formation' };
  my $o = ollama_with(same_unit_resp(same_unit => JSON::PP::true, reasoning => 'distinctive name, ages match'));
  my $j = judge_wrong_country_hit($o, $m, name => 'Foo Formation', rank_full => 'Formation',
    bottom => 90, top => 80, given_country_name => 'France');
  is($j->{same_unit}, 1);
  ok(!$j->{pipeline_error});

  $o = ollama_with(same_unit_resp(same_unit => JSON::PP::false));
  $j = judge_wrong_country_hit($o, $m, name => 'Sandstone Formation', rank_full => 'Formation',
    bottom => 90, top => 80, given_country_name => 'France');
  is($j->{same_unit}, 0);

  $o = ollama_with(content_resp('nope'), content_resp('still nope'), content_resp('nope again'));
  $j = judge_wrong_country_hit($o, $m, name => 'Foo', rank_full => 'Formation', bottom => 1, top => 1,
    given_country_name => 'France');
  ok($j->{pipeline_error}, 'malformed on every attempt -> pipeline_error, not a silent guess');
}

# --- determine_wrong_country --------------------------------------------------

my %base = (name => 'Foo Formation', rank_full => 'Formation', bottom => 90, top => 80,
            given_country_name => 'France', given_cc => 'FR');

# no mismatched hits at all
is_deeply(determine_wrong_country(%base, country_mismatch => [], ollama => undef),
  { status => 'none' }, 'nothing to decide');

# cross-border rescue takes priority, no LLM call needed
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [{ country_mentioned => 'Germany', hit => $hit, age_tier => 1 }],
    sibling_ccs => ['DE']);
  is($r->{status}, 'cross_border_rescue');
  is($r->{matched_country}, 'DE');
  is($r->{hit}, $hit, 'carries the matched mismatch entry\'s own hit (2026-10-06, for a bibliographic_reference citation)');
  is($r->{rank_correction_candidate}, undef, 'no rank stated in the hit -> no correction candidate');
}

# genuine wrong country: same_unit confirmed, no sibling to rescue via
{
  my $o = ollama_with(same_unit_resp());
  my $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [{ country_mentioned => 'Germany', hit => $hit, age_tier => 1 }],
    sibling_ccs => ['FR']);   # given country's own code, not a rescue match
  is($r->{status}, 'wrong_country');
  is_deeply($r->{countries}, ['Germany']);
  is($r->{hit}, $hit, 'carries the confirming mismatch entry\'s hit');
  is($r->{rank_correction_candidate}, undef, 'no rank stated in the hit -> no correction candidate');
}

# --- rank_correction_candidate (2026-10-23 user finding: a real gap) --------
# A hit confirming the same unit in a neighboring country can ALSO state a
# different rank than this row's own given rank -- that signal used to be
# silently dropped for both outcomes; now it rides along the same way a
# given-country Valid's own rank_correction_candidate already does.
{
  # cross_border_rescue: the matched entry states a different rank
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [{ country_mentioned => 'Germany', hit => $hit, age_tier => 1,
                            rank_stated_in_hit => 'Member' }],
    sibling_ccs => ['DE']);
  is($r->{status}, 'cross_border_rescue');
  is($r->{rank_correction_candidate}, 'Member', 'differing rank stated in the rescuing hit is surfaced');

  # cross_border_rescue: the matched entry states the SAME rank -> no candidate
  $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [{ country_mentioned => 'Germany', hit => $hit, age_tier => 1,
                            rank_stated_in_hit => 'Formation' }],
    sibling_ccs => ['DE']);
  is($r->{rank_correction_candidate}, undef, 'rank matches given rank -> no spurious candidate');

  # genuine wrong_country: the confirming entry states a different rank
  $o = ollama_with(same_unit_resp());
  $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [{ country_mentioned => 'Germany', hit => $hit, age_tier => 1,
                            rank_stated_in_hit => 'Member' }],
    sibling_ccs => ['FR']);
  is($r->{status}, 'wrong_country');
  is($r->{rank_correction_candidate}, 'Member', 'differing rank from the confirming hit is surfaced for wrong_country too');
}

# coincidental homonym: judged not the same unit -> discarded
{
  my $o = ollama_with(same_unit_resp(same_unit => JSON::PP::false));
  my $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [{ country_mentioned => 'Germany', hit => $hit, age_tier => 3 }],
    sibling_ccs => []);
  is($r->{status}, 'homonym');
}

# multiple mismatched hits, more than one country confirmed -> both captured,
# deduped
{
  my $o = ollama_with(same_unit_resp(), same_unit_resp(), same_unit_resp(same_unit => JSON::PP::false));
  my $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [
      { country_mentioned => 'Germany', hit => $hit, age_tier => 1 },
      { country_mentioned => 'Germany', hit => $hit, age_tier => 1 },   # duplicate country
      { country_mentioned => 'Austria', hit => $hit, age_tier => 2 },   # judged homonym
    ],
    sibling_ccs => []);
  is($r->{status}, 'wrong_country');
  is_deeply($r->{countries}, ['Germany'], 'deduped, and the homonym-judged one excluded');
}

# a pipeline_error on one hit doesn't block a genuine confirmation from
# another (Austria is NOT a geological neighbor of given France, so it's
# the one that errors here -- Germany, a real neighbor, is the one that
# confirms)
{
  my $o = ollama_with(content_resp('nope'), content_resp('still nope'), content_resp('nope again'), same_unit_resp());
  my $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [
      { country_mentioned => 'Austria', hit => $hit, age_tier => 1 },
      { country_mentioned => 'Germany', hit => $hit, age_tier => 1 },
    ],
    sibling_ccs => []);
  is($r->{status}, 'wrong_country');
  is_deeply($r->{countries}, ['Germany']);
  ok($r->{judged}[0]{judgment}{pipeline_error}, 'the errored hit is still logged');
}

# --- geological-neighbor gate (2026-10-06 user decision) ---------------------

{
  ok(are_geological_neighbors('FR', 'DE'), 'France/Germany: real land border');
  ok(!are_geological_neighbors('FR', 'JP'), 'France/Japan: nowhere near each other');
  ok(are_geological_neighbors('UK', 'FR'), 'UK (pbdb code) is translated to GB for the lookup');
  ok(!are_geological_neighbors('FR', undef), 'undef country -> not a neighbor, not a crash');
  ok(!are_geological_neighbors('XK', 'RS'), 'no %neighbor entry at all (XK has no ISO code) -> not a neighbor');
}

# even an LLM-confirmed "same unit" does NOT become Wrong Country if the two
# countries aren't geological neighbors -- it's simply not counted as
# evidence, so this falls through to 'homonym' (toward Not Found) instead.
{
  my $o = ollama_with(same_unit_resp());   # same_unit => true
  my $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [{ country_mentioned => 'Japan', hit => $hit, age_tier => 1 }],
    sibling_ccs => []);
  is($r->{status}, 'homonym', 'same_unit=true but not geological neighbors -> not Wrong Country');
}

# mixed: one neighbor (confirms), one non-neighbor (rejected despite
# same_unit=true) -> only the real neighbor's country is reported
{
  my $o = ollama_with(same_unit_resp(), same_unit_resp());
  my $r = determine_wrong_country(%base, ollama => $o,
    country_mismatch => [
      { country_mentioned => 'Germany', hit => $hit, age_tier => 1 },   # FR-DE: real neighbor
      { country_mentioned => 'Japan',   hit => $hit, age_tier => 1 },   # FR-JP: not a neighbor
    ],
    sibling_ccs => []);
  is($r->{status}, 'wrong_country');
  is_deeply($r->{countries}, ['Germany'], 'only the geologically-plausible country counts');
}

done_testing;
