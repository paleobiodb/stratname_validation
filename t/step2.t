# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratIntervalDB;
use StratAgeTool;
use StratOllama;
use StratStep2 qw(is_rocktype_variant is_adjectival_variant deterministic_candidates
                   generate_llm_candidates judge_same_unit_hit verify_step2);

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
sub same_unit_resp { my (%f) = @_;
  content_resp(JSON::PP::encode_json({ same_unit => JSON::PP::true, reasoning => 'x', %f })) }

my %base_ctx = (name => 'Foo Formation', cc => 'FR', bottom => 90, top => 60,
                country_name => 'France', country_terms => ['France'], rank_full => 'Formation',
                db => $db, tools => $tools);

# --- is_rocktype_variant ----------------------------------------------------
# (2026-10-22 user decision, real example #9242 "Hangenberg Kalk"/"Hangenberg
# Limestone"/"Hangenberg Shale": same base name, missing or different
# rock-type/generic word -> Additional name, not Misspelling and not Valid
# -- supersedes the narrower 2026-10-06 root_plus_rocktype-is-Valid verdict,
# see is_root_plus_rocktype's own doc comment above.)
{
  my @classes = (['Limestone', 'Formation', 'Fm'], ['Bed', 'Beds']);
  ok(is_rocktype_variant('Foo Limestone', 'Foo Formation', \@classes),
    'same stem, different word in the same class -> rocktype variant');
  ok(is_rocktype_variant('Foo', 'Foo Formation', \@classes),
    'bare root vs. decorated -> also a rocktype variant (subsumes is_root_plus_rocktype)');
  ok(is_rocktype_variant('Foo Formation', 'Foo', \@classes), 'symmetric for the reversed bare case');
  ok(!is_rocktype_variant('Foo Sandstone', 'Foo Formation', \@classes), 'not in any class -> no match');
  ok(!is_rocktype_variant('Foo Formation', 'Foo Formation', \@classes), 'identical names -> no match');
  ok(!is_rocktype_variant('Foo Limestone', 'Bar Formation', \@classes), 'stems differ -> no match');
  ok(!is_rocktype_variant('Foo Limestone', 'Foo Formation', []), 'empty class list -> never fires');
}

# --- is_adjectival_variant ("-an"/"-ian"/"-er") -----------------------------
{
  ok(is_adjectival_variant('Aachen', 'Aachenian'), 'stem + "ian" -> adjectival variant');
  ok(is_adjectival_variant('Aachenian', 'Aachen'), 'symmetric: the longer form on the left also matches');
  ok(is_adjectival_variant('Iran', 'Iranian'), 'stem + "an" -> adjectival variant');
  ok(is_adjectival_variant('Iranian', 'Iran'), 'symmetric for "-an" too');
  ok(is_adjectival_variant('Honsel', 'Honseler'),
    'stem + "er" -> adjectival variant (2026-10-22, real example #9873)');
  ok(is_adjectival_variant('Honseler', 'Honsel'), 'symmetric for "-er" too');
  ok(!is_adjectival_variant('Aachen', 'Aachen'), 'identical name -> no match');
  ok(!is_adjectival_variant('Aachen', 'Berlin'), 'unrelated names -> no match');
  ok(!is_adjectival_variant('Aachen', 'Aachenite'), 'a different trailing suffix ("-ite") does not match');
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

# --- judge_same_unit_hit ------------------------------------------------------
# (2026-10-23 user decision: grounded same-unit verification for an
# LLM-generated candidate that independently confirms via search -- see its
# own doc comment in StratStep2.pm for the real false positives this fixes.)
{
  my $hit = { title => 'The Merksplas Formation of northern Belgium', venue => 'v', year => 2020 };
  my ($o) = ollama_with(same_unit_resp(same_unit => JSON::PP::true, reasoning => 'stated synonym in the hit'));
  my $j = judge_same_unit_hit($o, 'Merksem', 'Merksplas', 'translation', $hit,
    rank_full => 'Formation', country_name => 'Belgium', bottom => 5, top => 2);
  is($j->{same_unit}, 1);
  ok(!$j->{pipeline_error});

  ($o) = ollama_with(same_unit_resp(same_unit => JSON::PP::false, reasoning => 'different formation, no connection stated'));
  $j = judge_same_unit_hit($o, 'Merksem', 'Merksplas', 'translation', $hit,
    rank_full => 'Formation', country_name => 'Belgium', bottom => 5, top => 2);
  is($j->{same_unit}, 0);

  ($o) = ollama_with(content_resp('nope'), content_resp('still nope'), content_resp('nope again'));
  $j = judge_same_unit_hit($o, 'Foo', 'Bar', 'word_level', $hit,
    rank_full => 'Formation', country_name => 'France', bottom => 1, top => 1);
  ok($j->{pipeline_error}, 'malformed on every attempt -> pipeline_error, not a silent guess');
}

# --- verify_step2 -------------------------------------------------------------

# (a) rocktype-variant fast path: no search, no LLM call at all. "Formation"
# and "Fm" are both in the same suffix class (the SAME per-language generic
# word pool a real rock-type word like "Limestone" also lives in, Section 11
# Q13), so this is the identical relationship as #9242's real "Hangenberg
# Kalk"/"Hangenberg Limestone" -- Additional name, not Misspelling (this
# used to be the "suffix fast path -> instant Misspelling" case before
# 2026-10-22; see is_rocktype_variant's doc comment for why it changed).
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, ollama => $o,
    siblings => [{ name => 'Foo Fm', confirmed => 1 }],
    suffix_classes => [['Formation', 'Fm']],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'additional_name');
  is($r->{target}, 'Foo Fm');
  is($r->{source}, 'rocktype_variant');
}

# (a1b) adjectival variant via the fast path (a CONFIRMED sibling): a bare
# place name and its own adjectival/genitive form are both legitimate names
# for the same place, not a spelling error (2026-10-22 user decision, real
# example #9084/#9873 class: "Honsel"/"Honseler") -- Additional name, not
# Misspelling, and also no search/LLM call, same as the other fast paths.
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, name => 'Honsel', ollama => $o,
    siblings => [{ name => 'Honseler', confirmed => 1 }],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'additional_name', 'bare name vs. confirmed adjectival sibling -> additional_name, not misspelling');
  is($r->{target}, 'Honseler');
  is($r->{source}, 'adjectival_variant');
}

# (a2) root-plus-rocktype: a bare CONFIRMED sibling (the "root") plus this
# name being that root with one trailing generic rock-type word -- Additional
# name (2026-10-22 user decision, superseding the narrower 2026-10-06
# "Valid, nothing to correct" verdict for this exact bare-vs-decorated
# shape, from real concept 16685: "Roblin" confirmed valid, siblings "Roblin
# Beds"/"Roblin Schichten"). No search, no LLM call.
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, ollama => $o,
    siblings => [{ name => 'Foo', confirmed => 1 }],
    suffix_classes => [['Formation', 'Fm']],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'additional_name', '"Foo Formation" with bare confirmed sibling "Foo" -> Additional name');
  is($r->{source}, 'rocktype_variant');
  is($r->{target}, 'Foo');
}

# (a3) same rule, reversed: THIS name is the bare root, and the confirmed
# sibling carries the rock-type word.
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, name => 'Foo', ollama => $o,
    siblings => [{ name => 'Foo Formation', confirmed => 1 }],
    suffix_classes => [['Formation', 'Fm']],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'additional_name', 'reversed: bare "Foo" with confirmed "Foo Formation" sibling -> Additional name');
  is($r->{source}, 'rocktype_variant');
}

# (a4) a German rock-type word (suffix_classes pools every language's
# generic word list) works the same way as the English one.
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, name => 'Roblin Schichten', ollama => $o,
    siblings => [{ name => 'Roblin', confirmed => 1 }],
    suffix_classes => [['Beds', 'Schichten']],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'additional_name', '"Roblin Schichten" (German) with bare confirmed "Roblin" -> Additional name');
}

# (a5) base name same, DIFFERENT rock-type words on both sides (neither
# bare) -- the brand-new case beyond is_root_plus_rocktype's old scope, real
# example #9242: "Hangenberg Kalk" ("Kalk" = German for limestone) vs.
# confirmed sibling "Hangenberg Limestone" and (separately) "Hangenberg
# Shale" -- a genuinely different lithology, not even a translation.
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = verify_step2(%base_ctx, name => 'Hangenberg Kalk', ollama => $o,
    siblings => [{ name => 'Hangenberg Limestone', confirmed => 1 }],
    suffix_classes => [['kalk'], ['limestone', 'shale']],
    hits_for => sub { die "should never be called\n" });
  is($r->{status}, 'additional_name', 'different rock-type words, same base -> Additional name');
  is($r->{target}, 'Hangenberg Limestone');
  is($r->{source}, 'rocktype_variant');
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

# (b2) a NOT-YET-confirmed sibling's literal spelling is searched, confirms
# live, AND is a rocktype-variant match for this name -- Additional name,
# same as the (a2)/(a3)/(a4)/(a5) fast-path cases above, just reached via a
# live search instead of the pipeline's confirmed-so-far tracking. Caught
# live, 2026-10-20 (a real Germany sample run): the fast path only fires for
# a sibling already marked `confirmed` when THIS row started, so a sibling
# reached LATER in the same group -- and only confirmed by this very call --
# was falling through to the plain sibling loop below and getting
# mislabeled Misspelling ("Adorf Bänderschiefer" vs. sibling "Adorf";
# "Dasberg Sandstone" vs. sibling "Dasberg").
{
  my ($o) = ollama_with(content_resp(), judgment_resp());
  my $r = verify_step2(%base_ctx, ollama => $o,
    siblings => [{ name => 'Foo', confirmed => 0 }],
    suffix_classes => [['Formation', 'Fm']],
    hits_for => sub { $_[0] eq 'Foo Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'additional_name', 'not-yet-confirmed root sibling, found live -> Additional name, not Misspelling');
  is($r->{source}, 'rocktype_variant');
  is($r->{target}, 'Foo');
}

# (b3) same adjectival-variant rule as (a1b), but reached via a live search
# against a NOT-YET-confirmed sibling instead of the fast path -- real
# example #9084: "Göttelborner" confirmed against sibling "Göttelborn",
# which wasn't yet marked confirmed when "Göttelborner" itself started
# (processed earlier in the same group).
{
  my ($o) = ollama_with(content_resp(), judgment_resp());
  my $r = verify_step2(%base_ctx, name => 'Göttelborner', ollama => $o,
    siblings => [{ name => 'Göttelborn', confirmed => 0 }],
    hits_for => sub { $_[0] eq 'Göttelborn Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'additional_name', 'adjectival sibling confirmed live -> additional_name, not misspelling');
  is($r->{target}, 'Göttelborn');
  is($r->{source}, 'adjectival_variant');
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
# (and passes the grounded same-unit check below -- see (d7) for it saying no)
{
  my ($o) = ollama_with(
    candidates_resp({ spelling => 'Foo Baz', category => 'typo', rationale => 'x' }),
    content_resp(), judgment_resp(), same_unit_resp(),
  );
  my $r = verify_step2(%base_ctx, name => 'Foo Bar', ollama => $o,
    siblings => [],
    hits_for => sub { $_[0] eq 'Foo Baz Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'misspelling');
  is($r->{target}, 'Foo Baz');
  is($r->{source}, 'typo');
}

# (d2) an LLM candidate that's a real, confirmable unit but NOT actually
# close to the given spelling -> rejected before it's even searched, not
# accepted as a misspelling. Caught live, 2026-10-20 (a real Germany sample
# run): the LLM's own "word_level" category proposed "Bergdorf" for "Dorp"
# and "Gipskeuper"/"Schilfsandstein" for "Feuerletten" -- each a genuinely
# different, independently-confirmable real unit, which used to get accepted
# as "the correction" once the search-and-judge step confirmed it existed at
# all. hits_for below dies if ever called with the implausible candidate's
# search term, proving it's filtered out before costing a search/LLM call.
{
  my ($o) = ollama_with(candidates_resp({ spelling => 'Bergdorf', category => 'word_level', rationale => 'x' }));
  my $r = verify_step2(%base_ctx, name => 'Dorp', ollama => $o,
    siblings => [],
    hits_for => sub { die "should never search the implausible candidate '$_[0]'\n" });
  is($r->{status}, 'unresolved', 'an unrelated-word "correction" is rejected, not confirmed');
}

# (d2b) a pure word-REORDER (same words, different order) is still plausible,
# even though its raw character edit distance is large -- a recognized
# pattern for Romance-language names (real France sample data: "Falun de
# Jeurs" / "Jeurs de Falun"), not evidence of a different unit.
{
  my ($o) = ollama_with(candidates_resp({ spelling => 'Bar Foo', category => 'word_level', rationale => 'x' }),
                         content_resp(), judgment_resp(), same_unit_resp());
  my $r = verify_step2(%base_ctx, name => 'Foo Bar', ollama => $o,
    siblings => [],
    hits_for => sub { $_[0] eq 'Bar Foo Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'misspelling', 'word reorder is searched and accepted, not rejected on edit distance alone');
  is($r->{target}, 'Bar Foo');
}

# (d3) the SAME plausibility gate does NOT apply to a sibling's literal
# spelling, however different it looks -- concept-group siblings are
# PBDB-curated as the same real unit regardless of spelling distance, by
# design (real example: France sample stratn_no=24906 "Vachères limestones"
# rescued by its own sibling "Calcaires de Vacheres" -- a French translation
# with essentially no character overlap with the given English name, but
# still the correct, intended documentation for this row, not a different
# stratum).
{
  my ($o) = ollama_with(content_resp(), judgment_resp());
  my $r = verify_step2(%base_ctx, name => 'Vacheres limestones', ollama => $o,
    siblings => [{ name => 'Calcaires de Vacheres', confirmed => 0 }],
    hits_for => sub { $_[0] eq 'Calcaires de Vacheres Formation'
      ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'misspelling', 'a wildly-different-looking sibling spelling still rescues the row');
  is($r->{target}, 'Calcaires de Vacheres');
  is($r->{source}, 'sibling');
}

# (d4) a "translation" category LLM candidate shares no characters with the
# original name at all -- normally rejected by the plausibility gate, but
# EXEMPT for this one category (2026-10-22 user decision: a translation is
# the same real unit under its conventional literature name in a different
# language, not a misspelling -- e.g. real Germany sample data "Copper
# Shale"/"Kupferschiefer"). Confirming it gets its own 'additional_name'
# status, not 'misspelling'.
{
  my ($o) = ollama_with(candidates_resp({ spelling => 'Kupferschiefer', category => 'translation', rationale => 'x' }),
                         content_resp(), judgment_resp(), same_unit_resp());
  my $r = verify_step2(%base_ctx, name => 'Copper Shale', ollama => $o,
    siblings => [],
    hits_for => sub { $_[0] eq 'Kupferschiefer Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'additional_name', 'a confirmed translation candidate gets its own status, not misspelling');
  is($r->{target}, 'Kupferschiefer');
  is($r->{source}, 'translation');
}

# (d5) a "word_level" candidate with the SAME low character overlap as (d4)
# is still rejected -- the exemption is specific to the 'translation'
# category label, not "anything orthographically unrelated that happens to
# confirm".
{
  my ($o) = ollama_with(candidates_resp({ spelling => 'Kupferschiefer', category => 'word_level', rationale => 'x' }));
  my $r = verify_step2(%base_ctx, name => 'Copper Shale', ollama => $o,
    siblings => [],
    hits_for => sub { die "should never search the implausible candidate '$_[0]'\n" });
  is($r->{status}, 'unresolved', 'the same spelling under "word_level" is still gated out');
}

# (d6) a "translation" candidate that's orthographically CLOSE to the
# original (would pass the plausibility gate on edit distance alone) still
# gets the 'additional_name' status, not 'misspelling' -- the category label
# decides the status, not how far apart the spellings look. Real Germany
# sample data, caught live 2026-10-22: #2017 "Belemniten-Schichten" (hyphen)
# vs. "Belemnitenschichten" (joined) -- a German compound-word hyphenation
# convention difference, not an error, even though it's a one-character
# edit.
{
  my ($o) = ollama_with(candidates_resp({ spelling => 'Belemnitenschichten', category => 'translation', rationale => 'x' }),
                         content_resp(), judgment_resp(), same_unit_resp());
  my $r = verify_step2(%base_ctx, name => 'Belemniten-Schichten', ollama => $o,
    siblings => [],
    hits_for => sub { $_[0] eq 'Belemnitenschichten Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'additional_name', 'a close-spelled but "translation"-labeled candidate still gets additional_name');
  is($r->{target}, 'Belemnitenschichten');
}

# (d7) a "translation" candidate that independently confirms as SOME real
# unit, but the grounded same-unit check says it's NOT actually the same
# unit as the original -- rejected, falls through to unresolved, not
# accepted as a false-positive additional_name. Real examples that
# motivated this (2026-10-23, a Belgium/Netherlands sample run): #3226
# "Burnotien" -> "Tournai" (an age term's type locality, not this
# formation); #15118 "Merksem" -> "Merksplas" (two different, unrelated
# real Belgian formations that only share a prefix).
{
  my ($o) = ollama_with(candidates_resp({ spelling => 'Merksplas', category => 'translation', rationale => 'x' }),
                         content_resp(), judgment_resp(),
                         same_unit_resp(same_unit => JSON::PP::false, reasoning => 'different, unrelated formation'));
  my $r = verify_step2(%base_ctx, name => 'Merksem', ollama => $o,
    siblings => [],
    hits_for => sub { $_[0] eq 'Merksplas Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'unresolved',
    'a real but DIFFERENT unit is rejected by the grounded same-unit check, not accepted as additional_name');
}

# (d8) the same-unit judgment itself malformed on every attempt ->
# pipeline_error treated the same as same_unit=>false -- this candidate
# just doesn't count, never a reason to fail the whole row.
{
  my ($o) = ollama_with(candidates_resp({ spelling => 'Kupferschiefer', category => 'translation', rationale => 'x' }),
                         content_resp(), judgment_resp(),
                         content_resp('nope'), content_resp('still nope'), content_resp('nope again'));
  my $r = verify_step2(%base_ctx, name => 'Copper Shale', ollama => $o,
    siblings => [],
    hits_for => sub { $_[0] eq 'Kupferschiefer Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{status}, 'unresolved', 'a malformed same-unit judgment is treated as a rejection, not a crash');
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
