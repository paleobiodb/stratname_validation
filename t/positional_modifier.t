# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings; use utf8;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use File::Temp qw(tempfile);
use JSON::PP;
use StratIntervalDB;
use StratAgeTool;
use StratOllama;
use StratPositionalModifier qw(load_exceptions save_exceptions add_exception check_both_forms);
binmode Test::More->builder->$_, ':utf8' for qw(output failure_output todo_output);

my $db = StratIntervalDB->new(rows => [
  { interval_name => 'Campanian',     bottom_age => 83.6, top_age => 72.2, scale_no => 1 },
  { interval_name => 'Maastrichtian', bottom_age => 72.2, top_age => 66,   scale_no => 1 },
]);
my $tools = [StratAgeTool::tool_schema()];

sub ollama_with {
  my (@resps) = @_;
  my $c = StratOllama->new(transport => sub {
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
sub content_resp { { message => { role => 'assistant', content => $_[0] // 'ok' } } }
sub judgment_resp {
  my (%f) = @_;
  my %d = (sufficient_context => JSON::PP::true, about_this_unit => JSON::PP::true,
            country_match => 'given', country_mentioned => '', rank_stated_in_hit => '', notes => 'ok', %f);
  return content_resp(JSON::PP::encode_json(\%d));
}

my %base_ctx = (cc => 'GB', bottom => 90, top => 80, country_name => 'United Kingdom',
                country_terms => ['United Kingdom'], rank_full => 'Bed', db => $db, tools => $tools);

# --- exceptions file round trip ----------------------------------------------
{
  my (undef, $path) = tempfile(SUFFIX => '.json', UNLINK => 1);
  unlink $path;   # doesn't exist yet
  is_deeply(load_exceptions($path), {}, 'missing file -> empty set');

  my $ex = {};
  add_exception($ex, 'Lower Bodenham Bone');
  add_exception($ex, 'Upper Bodenham Bone');
  save_exceptions($path, $ex);
  my $loaded = load_exceptions($path);
  is_deeply([ sort values %$loaded ], ['Lower Bodenham Bone', 'Upper Bodenham Bone'],
    'round-trips through the flat file');
  ok(exists $loaded->{lc 'lower bodenham bone'}, 'case-insensitive key');
  unlink $path;
}

# --- check_both_forms ---------------------------------------------------------

# no modifier at all -> not_applicable, nothing else attempted
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = check_both_forms(%base_ctx, name => 'Foo Formation', ollama => $o,
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'not_applicable');
}

# known exception -> valid_as_is immediately, no search/LLM at all
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = check_both_forms(%base_ctx, name => 'Lower Bodenham Bone', ollama => $o,
    exceptions => { 'lower bodenham bone' => 'Lower Bodenham Bone' },
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'valid_as_is');
  is($r->{source}, 'known_exception');
}

# the given (prefixed) form is attested -> valid as-is, flagged for the
# exceptions list. Rank is appended to the SEARCH query (the literature writes
# "Lower Bodenham Bone Bed", not the bare rank-stripped input form), but
# nothing bare-name-related in the result carries that suffix.
{
  my ($o) = ollama_with(content_resp(), judgment_resp());
  my $r = check_both_forms(%base_ctx, name => 'Lower Bodenham Bone', ollama => $o,
    hits_for => sub { $_[0] eq 'Lower Bodenham Bone Bed' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'valid_as_is');
  is($r->{source}, 'both_forms');
  ok($r->{add_to_exceptions}, 'caller should persist this as a known exception');
}

# only the stripped form is attested -> Misspelling, prefix wasn't real.
# Reported target is the bare stripped name, no rank word added.
{
  my ($o) = ollama_with(content_resp(), judgment_resp());
  my $r = check_both_forms(%base_ctx, name => 'Upper Visby', ollama => $o,
    hits_for => sub { $_[0] eq 'Visby Bed' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Visby');
  is($r->{source}, 'modifier_stripped');
}

# neither form attested -> unresolved, falls through to Step 2
{
  my ($o) = ollama_with();
  my $r = check_both_forms(%base_ctx, name => 'Upper Zorbulon', ollama => $o,
    hits_for => sub { () });
  is($r->{status}, 'unresolved');
}

# swapped prefix: given form ("Lower") doesn't confirm at all (no hits), but
# the swapped form ("Upper") does -> Misspelling pointing at the swapped form
# (bare, no rank word added)
{
  my $o = ollama_with(content_resp(), judgment_resp());   # only the swapped-form search returns a hit
  my $r = check_both_forms(%base_ctx, name => 'Lower Bodenham Bone', ollama => $o,
    hits_for => sub { $_[0] eq 'Upper Bodenham Bone Bed' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Upper Bodenham Bone');
  is($r->{source}, 'swapped_prefix');
}

# swapped prefix preferred over accepting the given form as Valid-but-suspect:
# both forms get real hits, and the actual StratAge tier computation (via a
# real lookup_age tool call) is what decides it -- given resolves to
# Maastrichtian (72.2-66), a suspect match for bottom/top=84/71; swapped
# resolves to Campanian (83.6-72.2), a clean one.
{
  my $o = ollama_with(
    toolcall_resp('Maastrichtian'), content_resp(), judgment_resp(),   # full ("Lower..."): age-suspect
    toolcall_resp('Campanian'),     content_resp(), judgment_resp(),   # swapped ("Upper..."): clean
  );
  my $r = check_both_forms(%base_ctx, name => 'Lower Bodenham Bone', bottom => 84, top => 71, ollama => $o,
    hits_for => sub {
      return () if $_[0] eq 'Bodenham Bone Bed';   # stripped form: no hits at all
      return ({ source => 's2', title => "hit for $_[0]", venue => 'v', year => 2020 });
    });
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Upper Bodenham Bone');
  is($r->{source}, 'swapped_prefix', 'swap preferred over Valid-but-Age-suspect on the given form');
}

done_testing;
