# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratIntervalDB;
use StratAgeTool;
use StratOllama;
use StratStep2 qw(suffix_fastpath_misspelling deterministic_candidates
                   generate_llm_candidates verify_step2);

my $db = StratIntervalDB->new(rows => [
  { interval_name => 'Campanian',     bottom_age => 83.6, top_age => 72.2, scale_no => 1 },
  { interval_name => 'Maastrichtian', bottom_age => 72.2, top_age => 66,   scale_no => 1 },
]);
my $tools = [StratAgeTool::tool_schema()];

sub ollama_with {
  my (@resps) = @_;
  my $c = StratOllama->new(max_tool_rounds => 5, transport => sub {
    my ($url, $json) = @_;
    my $r = shift(@resps) or die "ollama_with: ran out of canned responses (asked: "
      . JSON::PP::decode_json($json)->{messages}[-1]{content} . ")\n";
    return { status => 200, content => JSON::PP::encode_json($r) };
  });
  $c->register_tool('lookup_age', sub { StratAgeTool::call_lookup_age($db, $_[0]) });
  return ($c, \@resps);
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
sub candidates_resp { my (@c) = @_; content_resp(JSON::PP::encode_json({ candidates => \@c })) }
sub pick_resp { my ($spelling) = @_; content_resp(JSON::PP::encode_json({ chosen_spelling => $spelling, reasoning => 'x' })) }

my %base_ctx = (name => 'Foo Formation', cc => 'FR', bottom => 90, top => 60,
                country_name => 'France', country_terms => ['France'], rank_full => 'Formation',
                db => $db, tools => $tools);

# --- suffix_fastpath_misspelling -------------------------------------------
{
  my @classes = (['Limestone', 'Formation', 'Fm'], ['Bed', 'Beds']);
  is(suffix_fastpath_misspelling('Foo Limestone', 'Foo Formation', \@classes), 'Foo Formation',
    'same class, different suffix -> fast path');
  is(suffix_fastpath_misspelling('Foo Sandstone', 'Foo Formation', \@classes), undef, 'not in any class');
  is(suffix_fastpath_misspelling('Foo Formation', 'Foo Formation', \@classes), undef, 'identical suffix -> no fast path');
  is(suffix_fastpath_misspelling('Foo Limestone', 'Bar Formation', \@classes), undef, 'stems differ');
  is(suffix_fastpath_misspelling('Foo Limestone', 'Foo Formation', []), undef, 'empty class list -> never fires');
}

# --- suffix_fastpath_misspelling: adjectival -an/-ian variant --------------
{
  is(suffix_fastpath_misspelling('Aachen', 'Aachenian', []), 'Aachenian',
    'stem + "ian" -> fast path, even with no suffix_classes at all');
  is(suffix_fastpath_misspelling('Aachenian', 'Aachen', undef), 'Aachen',
    'symmetric: the longer form on the left also matches, undef classes tolerated too');
  is(suffix_fastpath_misspelling('Iran', 'Iranian', []), 'Iranian', 'stem + "an" -> fast path');
  is(suffix_fastpath_misspelling('Iranian', 'Iran', []), 'Iran', 'symmetric for "-an" too');
  is(suffix_fastpath_misspelling('Aachen', 'Aachen', []), undef, 'identical name -> no fast path');
  is(suffix_fastpath_misspelling('Aachen', 'Berlin', []), undef, 'unrelated names -> no fast path');
  is(suffix_fastpath_misspelling('Aachen', 'Aachenite', []), undef,
    'a different trailing suffix ("-ite") does not fast-path');
}

# --- deterministic_candidates ------------------------------------------------
{
  my @c = deterministic_candidates('Foo Limesetone', 'FR');
  is_deeply(\@c, [{ spelling => 'Foo Limestone', category => 'generic_typo' }], 'generic typo correction');
  @c = deterministic_candidates('Upper Bodenham Bone Bed', 'GB');
  is_deeply(\@c, [{ spelling => 'Bodenham Bone Bed', category => 'positional_modifier' }], 'modifier stripped');
  @c = deterministic_candidates('Foo Formation', 'US');
  is_deeply(\@c, [], 'nothing to fix -> empty list');
}

# --- generate_llm_candidates --------------------------------------------------
{
  my ($o) = ollama_with(candidates_resp({ spelling => 'Foo Formasion', category => 'typo', rationale => 'x' }));
  my @c = generate_llm_candidates($o, name => 'Foo Formaton', country_name => 'France', rank_full => 'Formation');
  is_deeply(\@c, [{ spelling => 'Foo Formasion', category => 'typo', rationale => 'x' }], 'valid response');

  ($o) = ollama_with(content_resp('{"nope":1}'), candidates_resp({ spelling => 'Foo Fixed', category => 'typo', rationale => 'x' }));
  @c = generate_llm_candidates($o, name => 'Foo', country_name => 'France', rank_full => 'Formation');
  is(scalar @c, 1, 'recovers after one corrective retry');

  ($o) = ollama_with(content_resp('nope'), content_resp('still nope'), content_resp('nope again'));
  @c = generate_llm_candidates($o, name => 'Foo', country_name => 'France', rank_full => 'Formation');
  is_deeply(\@c, [], 'malformed on every attempt -> empty list, not fatal');

  ($o) = ollama_with(candidates_resp());
  @c = generate_llm_candidates($o, name => 'Foo', country_name => 'France', rank_full => 'Formation');
  is_deeply(\@c, [], 'legitimate empty candidates array is accepted immediately (only one call)');

  ($o) = ollama_with(candidates_resp({ spelling => 'Foo', category => 'typo', rationale => 'x' }));
  @c = generate_llm_candidates($o, name => 'Foo', country_name => 'France', rank_full => 'Formation');
  is_deeply(\@c, [], 'a candidate identical to the original name is filtered out');
}

# --- verify_step2 -------------------------------------------------------------

# (a) suffix fast path: no search, no LLM call at all
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, ollama => $o,
    siblings => [{ name => 'Foo Fm', confirmed => 1 }],
    suffix_classes => [['Formation', 'Fm']],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Foo Fm');
  is($r->{source}, 'suffix_fastpath');
}

# (a2) root-plus-rocktype: a bare CONFIRMED sibling (the "root") plus this
# name being that root with one trailing generic rock-type word is Valid,
# not Misspelling -- there's nothing to correct (2026-10-06 user decision,
# from real concept 16685: "Roblin" confirmed valid, "Roblin Beds" and its
# German translation "Roblin Schichten" should be Valid too, not
# Misspelling). No search, no LLM call.
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, ollama => $o,
    siblings => [{ name => 'Foo', confirmed => 1 }],
    suffix_classes => [['Formation', 'Fm']],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'valid', '"Foo Formation" with bare confirmed sibling "Foo" -> Valid');
  is($r->{source}, 'root_plus_rocktype');
  is($r->{matched_sibling}, 'Foo');
}

# (a3) same rule, reversed: THIS name is the bare root, and the confirmed
# sibling carries the rock-type word.
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, name => 'Foo', ollama => $o,
    siblings => [{ name => 'Foo Formation', confirmed => 1 }],
    suffix_classes => [['Formation', 'Fm']],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'valid', 'reversed: bare "Foo" with confirmed "Foo Formation" sibling -> Valid');
  is($r->{source}, 'root_plus_rocktype');
}

# (a4) a German rock-type word (suffix_classes pools every language's
# generic word list) works the same way as the English one.
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, name => 'Roblin Schichten', ollama => $o,
    siblings => [{ name => 'Roblin', confirmed => 1 }],
    suffix_classes => [['Beds', 'Schichten']],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'valid', '"Roblin Schichten" (German) with bare confirmed "Roblin" -> Valid');
}

# (b) a sibling's literal spelling is searched and confirms. The row's rank is
# appended for the search query itself (the literature writes "Foo Fm Alt
# Formation", not the bare rank-stripped input form), but the reported
# `target` stays bare, matching the dataset's own convention.
{
  my @searched;
  my ($o) = ollama_with(content_resp(), judgment_resp());
  my $r = verify_step2(%base_ctx, ollama => $o,
    siblings => [{ name => 'Foo Fm Alt', confirmed => 0 }],
    hits_for => sub { push @searched, $_[0];
      $_[0] eq 'Foo Fm Alt Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is_deeply(\@searched, ['Foo Fm Alt Formation'], 'rank appended to the search query, not the bare candidate');
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Foo Fm Alt', 'reported target is the bare spelling, no rank word added');
  is($r->{source}, 'sibling');
  is($r->{citation}{title}, 'x', 'citation captured');
}

# (c) no sibling confirms -> deterministic (generic-typo) candidate succeeds,
# LLM candidate generation is never invoked
{
  my ($o) = ollama_with(content_resp(), judgment_resp());
  my $r = verify_step2(%base_ctx, name => 'Foo Limesetone', ollama => $o,
    siblings => [],
    hits_for => sub { $_[0] eq 'Foo Limestone Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Foo Limestone');
  is($r->{source}, 'generic_typo');
}

# (d) deterministic candidates find nothing -> LLM-generated candidate succeeds
{
  my ($o) = ollama_with(
    candidates_resp({ spelling => 'Foo Baz', category => 'typo', rationale => 'x' }),
    content_resp(), judgment_resp(),
  );
  my $r = verify_step2(%base_ctx, name => 'Foo Bar', ollama => $o,
    siblings => [],
    hits_for => sub { $_[0] eq 'Foo Baz Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Foo Baz');
  is($r->{source}, 'typo');
}

# (e) two siblings both confirm -> LLM tie-break picks one
{
  my ($o) = ollama_with(
    content_resp(), judgment_resp(),   # sibling A
    content_resp(), judgment_resp(),   # sibling B
    pick_resp('Foo B'),                # tie-break
  );
  my $r = verify_step2(%base_ctx, ollama => $o,
    siblings => [{ name => 'Foo A', confirmed => 0 }, { name => 'Foo B', confirmed => 0 }],
    hits_for => sub { ({ source => 's2', title => "hit for $_[0]", venue => 'v', year => 2020 }) });
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Foo B', 'LLM tie-break choice respected');
  is(scalar @{ $r->{all_confirmed} }, 2, 'both confirmations recorded');
}

# (f) tie-break call malformed on every attempt -> deterministic fallback
# (prefers the clean tier-1 age match over the neutral/no-age one)
{
  my ($o) = ollama_with(
    toolcall_resp('Campanian'), content_resp(), judgment_resp(),   # sibling A: tier 1
    content_resp(), judgment_resp(),                               # sibling B: neutral (no age)
    content_resp('nope'), content_resp('still nope'), content_resp('nope again'), # tie-break exhausted
  );
  my $r = verify_step2(%base_ctx, bottom => 84, top => 71, ollama => $o,
    siblings => [{ name => 'Foo A', confirmed => 0 }, { name => 'Foo B', confirmed => 0 }],
    hits_for => sub { ({ source => 's2', title => "hit for $_[0]", venue => 'v', year => 2020 }) });
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Foo A', 'fallback prefers the tier-1 (clean age) candidate');
}

# (g) nothing confirms anywhere -> unresolved
{
  my ($o) = ollama_with(candidates_resp());
  my $r = verify_step2(%base_ctx, name => 'Foo Bar', ollama => $o,
    siblings => [],
    hits_for => sub { die "should never be called -- no candidates exist\n" });
  is($r->{status}, 'unresolved');
}

done_testing;
