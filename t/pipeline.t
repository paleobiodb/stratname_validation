# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratIntervalDB;
use StratAgeTool;
use StratOllama;
use StratHTTP;
use StratPipeline qw(process_name run_group);

my $db = StratIntervalDB->new(rows => []);
my $tools = [StratAgeTool::tool_schema()];

sub ollama_with {
  my (@resps) = @_;
  my $c = StratOllama->new(transport => sub {
    my ($url, $json) = @_;
    my $r = shift(@resps) or die "ollama_with: ran out of canned responses (asked: "
      . JSON::PP::decode_json($json)->{messages}[-1]{content} . ")\n";
    return { status => 200, content => JSON::PP::encode_json($r) };
  });
  $c->register_tool('lookup_age', sub { StratAgeTool::call_lookup_age($db, $_[0]) });
  return $c;
}
sub content_resp { { message => { role => 'assistant', content => $_[0] // 'ok' } } }
sub judgment_resp {
  my (%f) = @_;
  my %d = (sufficient_context => JSON::PP::true, about_this_unit => JSON::PP::true,
            country_match => 'given', country_mentioned => '', rank_stated_in_hit => '', notes => 'ok', %f);
  return content_resp(JSON::PP::encode_json(\%d));
}
sub candidates_resp { my (@c) = @_; content_resp(JSON::PP::encode_json({ candidates => \@c })) }
sub same_unit_resp { my (%f) = @_;
  content_resp(JSON::PP::encode_json({ same_unit => JSON::PP::true, reasoning => 'x', %f })) }

my %base_row = (stratn_no => 1, rank => 'Fm', cc => 'FR', early_age => 90, late_age => 60,
                rank_mode => 'soft', db => $db, tools => $tools);

# (a) plain name confirms directly via Step 1 -> valid, and the SEARCH query
# had the rank appended even though the input `name` doesn't include it
{
  my @searched;
  my $o = ollama_with(content_resp(), judgment_resp());
  my $r = process_name(%base_row, name => 'Foo', ollama => $o,
    hits_for => sub { push @searched, $_[0]; ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) });
  is($r->{raw_status}, 'valid');
  is($r->{stratn_no}, 1);
  is_deeply(\@searched, ['Foo Formation'], 'rank appended for search');
}

# (b) unconfirmed, no country mismatch -> falls through to Step 2, which finds
# nothing either -> unresolved
{
  my $o = ollama_with(candidates_resp());
  my $r = process_name(%base_row, name => 'Bar', ollama => $o, siblings => [],
    hits_for => sub { () });
  is($r->{raw_status}, 'unresolved');
  is_deeply($r->{rank_mismatch}, [], 'empty but present');
}

# (c) unconfirmed with a country mismatch, and Wrong Country confirms it
{
  my $o = ollama_with(
    content_resp('mentions Germany'), judgment_resp(country_match => 'other', country_mentioned => 'Germany'),
    content_resp(JSON::PP::encode_json({ same_unit => JSON::PP::true, reasoning => 'x' })),   # WrongCountry judgment
  );
  my $r = process_name(%base_row, name => 'Baz', ollama => $o, sibling_ccs => [],
    hits_for => sub { ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) });
  is($r->{raw_status}, 'wrong_country');
  is_deeply($r->{countries}, ['Germany']);
  is($r->{hit}{title}, 'x', 'the confirming mismatched hit is threaded through for a citation (2026-10-06)');
}

# (d) unconfirmed with a country mismatch that matches a sibling's own given
# country -> cross-border rescue, treated as valid (no Wrong Country flag, no
# LLM judgment call needed for it)
{
  my $o = ollama_with(content_resp('mentions Germany'), judgment_resp(country_match => 'other', country_mentioned => 'Germany'));
  my $r = process_name(%base_row, name => 'Qux', ollama => $o, sibling_ccs => ['DE'],
    hits_for => sub { ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) });
  is($r->{raw_status}, 'valid');
  is($r->{cross_border_rescue}, 'DE');
  is($r->{hit}{title}, 'x', 'the matched mismatch hit is threaded through for a citation (2026-10-06)');
}

# (c2)/(d2) the SAME two scenarios, but the mismatched hit ALSO states a
# different rank than this row's own given rank ('Fm') -- 2026-10-23 user
# finding: this used to be silently dropped for both outcomes; now it
# threads through as rank_correction_candidate on the raw result, same as
# the ordinary given-country Valid path already does.
{
  my $o = ollama_with(
    content_resp('mentions Germany'),
    judgment_resp(country_match => 'other', country_mentioned => 'Germany', rank_stated_in_hit => 'Mbr'),
    content_resp(JSON::PP::encode_json({ same_unit => JSON::PP::true, reasoning => 'x' })),
  );
  my $r = process_name(%base_row, name => 'Baz', ollama => $o, sibling_ccs => [],
    hits_for => sub { ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) });
  is($r->{raw_status}, 'wrong_country');
  is($r->{rank_correction_candidate}, 'Mbr', 'a differing rank in the Wrong Country hit is surfaced');
}
{
  my $o = ollama_with(content_resp('mentions Germany'),
    judgment_resp(country_match => 'other', country_mentioned => 'Germany', rank_stated_in_hit => 'Mbr'));
  my $r = process_name(%base_row, name => 'Qux', ollama => $o, sibling_ccs => ['DE'],
    hits_for => sub { ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) });
  is($r->{raw_status}, 'valid');
  is($r->{cross_border_rescue}, 'DE');
  is($r->{rank_correction_candidate}, 'Mbr', 'a differing rank in the cross-border rescuing hit is surfaced');
}

# (e) Step 2 finds a misspelling correction
{
  my $o = ollama_with(candidates_resp({ spelling => 'Fixed Bar', category => 'typo', rationale => 'x' }),
                       content_resp(), judgment_resp(), same_unit_resp());
  my $r = process_name(%base_row, name => 'Fixxed Bar', ollama => $o, siblings => [],
    hits_for => sub { $_[0] eq 'Fixed Bar Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{raw_status}, 'misspelling');
  is($r->{target}, 'Fixed Bar');
}

# (e1b) Step 2 confirms a translation, not a misspelling -- raw_status
# 'additional_name' (2026-10-22 user decision), carrying the same
# target/citation shape as (e) above.
{
  my $o = ollama_with(candidates_resp({ spelling => 'Kupferschiefer', category => 'translation', rationale => 'x' }),
                       content_resp(), judgment_resp(), same_unit_resp());
  my $r = process_name(%base_row, name => 'Copper Shale', ollama => $o, siblings => [],
    hits_for => sub { $_[0] eq 'Kupferschiefer Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{raw_status}, 'additional_name');
  is($r->{target}, 'Kupferschiefer');
}

# (e2) rocktype-variant: a bare CONFIRMED sibling plus this name being that
# root with a trailing generic rock-type word -> additional_name, not
# misspelling, no search/LLM call at all (2026-10-22 user decision,
# superseding the narrower 2026-10-06 "valid, nothing to correct" verdict
# for this exact bare-vs-decorated shape; real example: concept 16685,
# "Roblin" / "Roblin Beds" / "Roblin Schichten").
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my $r = process_name(%base_row, name => 'Foo Bar', ollama => $o,
    siblings => [{ name => 'Foo', confirmed => 1 }], suffix_classes => [['Bar']],
    hits_for => sub { () });   # Step 1's own search comes up empty, falls through to Step 2
  is($r->{raw_status}, 'additional_name', 'rocktype-variant via a confirmed sibling needs no LLM call at all');
}

# (f) positional-modifier name, already a known exception -> valid, no search/LLM
{
  my $o = StratOllama->new(transport => sub { die "should never be called\n" });
  my %ex = ('lower foo' => 'Lower Foo');
  my $r = process_name(%base_row, name => 'Lower Foo', ollama => $o, exceptions => \%ex,
    hits_for => sub { die "should never be called\n" });
  is($r->{raw_status}, 'valid');
}

# (g) positional-modifier name, given form confirms -> valid, and the
# exceptions hashref is updated in place
{
  my $o = ollama_with(content_resp(), judgment_resp());
  my %ex;
  my $r = process_name(%base_row, name => 'Lower Foo', ollama => $o, exceptions => \%ex,
    hits_for => sub { $_[0] eq 'Lower Foo Formation' ? ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) : () });
  is($r->{raw_status}, 'valid');
  ok(exists $ex{'lower foo'}, 'newly-confirmed modifier name added to the exceptions set');
}

# (i) DOI preliminary check (2026-10-06): a non-empty `doi` gets tried, xDD-
# only, before anything else -- a confirming hit there settles the row
# WITHOUT ever calling the ordinary `hits_for` search at all.
{
  my $o = ollama_with(content_resp(), judgment_resp());
  my $xdd = StratHTTP->new(sleep => sub {}, transport => sub {
    { status => 200, content => JSON::PP::encode_json({ success => { data =>
      [ { title => 'The Doi Unit Formation', highlight => ['about the Doi Unit'] } ] } }) } });
  my $r = process_name(%base_row, name => 'Doi Unit', ollama => $o, doi => '10.1000/aaa',
    xdd_http => $xdd, hits_for => sub { die "should never be called -- doi check should short-circuit\n" });
  is($r->{raw_status}, 'valid', 'a confirming doi-restricted hit settles the row without the ordinary search');
}

# (j) doi present but the restricted search finds nothing -> falls through to
# the ordinary pipeline exactly as if doi had never been given.
{
  my @searched;
  my $o = ollama_with(content_resp(), judgment_resp());
  my $xdd = StratHTTP->new(sleep => sub {}, transport => sub {
    { status => 200, content => JSON::PP::encode_json({ success => { data => [] } }) } });
  my $r = process_name(%base_row, name => 'Doi Unit', ollama => $o, doi => '10.1000/aaa',
    xdd_http => $xdd, hits_for => sub { push @searched, $_[0];
      ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) });
  is($r->{raw_status}, 'valid', 'falls through to the ordinary pipeline when the doi check finds nothing');
  is_deeply(\@searched, ['Doi Unit Formation'], 'ordinary search still ran after an empty doi check');
}

# (k) no doi at all (empty string, as most real rows have) -> the doi check
# is skipped entirely -- no xdd_http dependency, straight to the ordinary path.
{
  my $o = ollama_with(content_resp(), judgment_resp());
  my $r = process_name(%base_row, name => 'Foo', ollama => $o, doi => '',
    hits_for => sub { ({ source => 's2', title => 'x', venue => 'v', year => 2020 }) });
  is($r->{raw_status}, 'valid', 'empty doi is a no-op, not a crash from a missing xdd_http');
}

# (h) an exception anywhere in the chain becomes a pipeline_error, not a crash
{
  my $o = ollama_with();
  my $r = process_name(%base_row, name => 'Boom', ollama => $o,
    hits_for => sub { die "network exploded\n" });
  is($r->{raw_status}, 'pipeline_error');
  like($r->{note}, qr/network exploded/);
}

# --- run_group ---------------------------------------------------------------

# rank_mode: a name repeated at >1 distinct rank in the group is 'strict' for
# all its rows; a name appearing once is 'soft'
{
  my @rows = (
    { stratn_no => 1, rank => 'Fm',  name => 'Foo Unit', cc => 'FR', early_age => 90, late_age => 60 },
    { stratn_no => 2, rank => 'Mbr', name => 'Foo Unit', cc => 'FR', early_age => 90, late_age => 60 },
    { stratn_no => 3, rank => 'Fm',  name => 'Solo Unit', cc => 'FR', early_age => 90, late_age => 60 },
  );
  my %seen_modes;
  my $stub = sub { my (%a) = @_; $seen_modes{ $a{stratn_no} } = $a{rank_mode};
                    return { stratn_no => $a{stratn_no}, name => $a{name}, rank => $a{rank},
                             rank_mode => $a{rank_mode}, raw_status => 'unresolved' }; };
  run_group(\@rows, process_name => $stub);
  is($seen_modes{1}, 'strict', 'multi-rank name -> strict');
  is($seen_modes{2}, 'strict', 'multi-rank name -> strict');
  is($seen_modes{3}, 'soft', 'singleton name -> soft');
}

# siblings/sibling_ccs construction, and confirmed-so-far propagation across
# the loop (a row's siblings list reflects only PRIOR rows' outcomes so far)
{
  my @rows = (
    { stratn_no => 1, rank => 'Fm', name => 'Alpha', cc => 'FR', early_age => 90, late_age => 60 },
    { stratn_no => 2, rank => 'Fm', name => 'Beta',  cc => 'DE', early_age => 90, late_age => 60 },
    { stratn_no => 3, rank => 'Fm', name => 'Gamma', cc => 'FR', early_age => 90, late_age => 60 },
  );
  my @seen_args;
  my $stub = sub { my (%a) = @_; push @seen_args, { %a };
                    return { stratn_no => $a{stratn_no}, raw_status => ($a{stratn_no} == 1 ? 'valid' : 'unresolved') }; };
  run_group(\@rows, process_name => $stub);

  is_deeply([ sort map { $_->{name} } @{ $seen_args[0]{siblings} } ], ['Beta', 'Gamma'], 'row 1 sees the other two as siblings');
  is_deeply([ sort @{ $seen_args[0]{sibling_ccs} } ], ['DE', 'FR'], 'sibling_ccs deduped, excludes own cc appropriately');

  my ($alpha_sib) = grep { $_->{name} eq 'Alpha' } @{ $seen_args[1]{siblings} };
  is($alpha_sib->{confirmed}, 1, 'row 2 sees row 1 (already valid) as confirmed');
  my ($beta_sib) = grep { $_->{name} eq 'Beta' } @{ $seen_args[2]{siblings} };
  is($beta_sib->{confirmed}, 0, 'row 3 sees row 2 (unresolved) as not confirmed');
}

# %shared is threaded through to every call, minus the process_name override key
{
  my @rows = ({ stratn_no => 1, rank => 'Fm', name => 'Alpha', cc => 'FR', early_age => 90, late_age => 60 });
  my @seen_args;
  my $stub = sub { my (%a) = @_; push @seen_args, { %a }; return { stratn_no => 1, raw_status => 'unresolved' }; };
  run_group(\@rows, process_name => $stub, ollama => 'OLLAMA', db => 'DB');
  is($seen_args[0]{ollama}, 'OLLAMA');
  is($seen_args[0]{db}, 'DB');
  ok(!exists $seen_args[0]{process_name}, 'the override key itself is not leaked into process_name args');
}

# run_group times each process_name call and records it on the raw result
# (StratOutput's elapsed_seconds column)
{
  my @rows = ({ stratn_no => 1, rank => 'Fm', name => 'Alpha', cc => 'FR', early_age => 90, late_age => 60 });
  my $stub = sub { select(undef, undef, undef, 0.05); return { stratn_no => 1, raw_status => 'unresolved' }; };
  my $raw = run_group(\@rows, process_name => $stub);
  ok($raw->[0]{elapsed_seconds} >= 0.05, 'elapsed_seconds reflects the actual call duration')
    or diag "got: $raw->[0]{elapsed_seconds}";
}

done_testing;
