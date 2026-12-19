# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratIntervalDB;
use StratAgeTool;
use StratOllama;
use StratHTTP;
use StratStep1 qw(judge_hit verify_step1 fetch_hits fetch_doi_hits);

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
# Plain (character-level) encode, NOT JSON::PP::encode_json -- `content` here
# simulates the model's own text, which `ollama_with`'s transport will UTF8-
# byte-encode exactly ONCE (the real wire encoding); double-encoding it here
# too would mangle any non-ASCII character before it ever reaches the code
# under test (caught 2026-09-30 while testing the diacritic double-decode fix).
sub judgment_resp {
  my (%f) = @_;
  my %d = (sufficient_context => JSON::PP::true, about_this_unit => JSON::PP::true,
            country_match => 'given', country_mentioned => '', rank_stated_in_hit => '', notes => 'ok', %f);
  return content_resp(JSON::PP->new->encode(\%d));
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

# judge_hit: still malformed after every attempt -> distinct pipeline_error,
# not a silent real classification
{
  my $o = ollama_with(content_resp('no age mentioned here'),
                       content_resp('not json at all'),
                       content_resp('still not json'),
                       content_resp('nope, still not it'));
  my $j = judge_hit($o, $tools, $hit, %ctx);
  ok($j->{pipeline_error}, 'malformed on every attempt -> pipeline_error') or diag explain $j;
}

# judge_hit: a non-ASCII character in the model's own response (e.g. a
# diacritic in a place name it echoes back in `notes`) must not be mistaken
# for malformed JSON. Root-caused live 2026-09-30: every remaining
# "malformed judgment" pipeline_error in a real run involved a diacritic
# (Viganvár, Ørsted Dal, Çalta, Ghïtra, Cô Nôi) -- the model's JSON was
# always well-formed; a double UTF-8 decode (StratOllama already decodes the
# wire bytes once; re-decoding the resulting Perl string with ->utf8 again
# misreads its already-decoded characters as raw bytes) was the real bug.
{
  my $o = ollama_with(content_resp('no age mentioned here'),
                       judgment_resp(notes => "Confirms the Viganv\x{e1}r Limestone, in Hungary."));
  my $j = judge_hit($o, $tools, $hit, %ctx);
  ok(!$j->{pipeline_error}, 'a diacritic in the model\'s own response is not mistaken for malformed JSON')
    or diag explain $j;
  is($j->{notes}, "Confirms the Viganv\x{e1}r Limestone, in Hungary.", 'the accented text round-trips intact');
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

# a hit stating the rank as its code ("Fm") is the same rank as "Formation", not a correction
{
  my $o = ollama_with(content_resp('ok'), judgment_resp(rank_stated_in_hit => 'Fm'));
  my $r = verify_step1(name => 'Foo Formation', bottom => 90, top => 60, hits => [$hit],
                        ollama => $o, tools => $tools, db => $db, rank_mode => 'soft',
                        country_name => 'France', country_terms => ['France'], rank_full => 'Formation');
  is($r->{status}, 'valid');
  ok(!defined $r->{rank_correction_candidate}, 'rank code equal to the given rank is no correction');
}

# verify_step1: a pipeline_error hit is skipped (not fatal, not miscounted),
# and the run continues to the next hit
{
  my $hit2 = { %$hit, title => 'second paper' };
  my $o = ollama_with(
    content_resp('x'), content_resp('not json'), content_resp('still not json'), content_resp('nope'), # hit 1: malformed every attempt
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
    content_resp('x'), content_resp('not json'), content_resp('still not json'), content_resp('nope'), # hit 1: malformed every attempt
    content_resp('y'), content_resp('not json'), content_resp('still not json'), content_resp('nope'), # hit 2: malformed every attempt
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
  my $s2_ok = s2_returning({ title => 'A paper about the Foo Formation', paperId => 'p1' });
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

# fetch_hits: the name-presence pre-filter -- a hit whose title/text never
# mentions the searched name (likely a spurious match on the standing
# "fossils"/country/interval extra terms alone) is dropped before it ever
# reaches judge_hit; a hit that does mention it survives.
{
  my $s2 = s2_returning(
    { title => 'Sedimentology of the Foo Formation', paperId => 'p1' },      # mentions it -> kept
    { title => 'An unrelated paper about fossils elsewhere', paperId => 'p2' }, # doesn't -> dropped
  );
  my @hits = fetch_hits('Foo Formation', $s2, xdd_returning());
  is(scalar(@hits), 1, 'only the hit that actually mentions the name survives');
  is($hits[0]{title}, 'Sedimentology of the Foo Formation');
}

# fetch_hits: filter_name overrides what the presence check looks for --
# needed when $name has something OTHER than a rank word appended (e.g.
# StratStep1b's interval-enriched retry query, "Foo Formation Maastrichtian")
# so a genuine hit isn't wrongly rejected for not also stating that appended
# extra verbatim (caught via t/search.t's live ladder scenario, 2026-09-29).
{
  my $s2 = s2_returning({ title => 'The Foo Formation of the region', paperId => 'p1' });
  my @hits = fetch_hits('Foo Formation Maastrichtian', $s2, xdd_returning(), filter_name => 'Foo Formation');
  is(scalar(@hits), 1, 'filter_name is checked instead of the full (interval-appended) search term');
}

# fetch_hits: the check strips a trailing rank word from the query term first
# -- a hit that mentions the bare stem ("Aachen") but not the rank-appended
# search string ("Aachen Formation") still counts as mentioning the name.
{
  my $s2 = s2_returning({ title => 'The Aachen sequence and its fauna', paperId => 'p1' });
  my @hits = fetch_hits('Aachen Formation', $s2, xdd_returning());
  is(scalar(@hits), 1, 'rank word is stripped before checking for the core stem');
}

# fetch_hits: the filter checks title+text together, and is case-insensitive.
{
  my $s2 = s2_returning({ title => 'A survey', abstract => 'This paper concerns the FOO FORMATION.', paperId => 'p1' });
  my @hits = fetch_hits('Foo Formation', $s2, xdd_returning());
  is(scalar(@hits), 1, 'checks text as well as title, case-insensitively');
}

# fetch_hits: diacritics are folded before comparing, so an accented query
# matches an unaccented hit and vice versa (2026-09-29 user decision).
{
  my $s2 = s2_returning({ title => "Sedimentology of the Gres d'Annot Sandstone", paperId => 'p1' });
  my @hits = fetch_hits("Grès d'Annot Formation", $s2, xdd_returning());
  is(scalar(@hits), 1, 'accented query matches an unaccented hit');

  my $s2b = s2_returning({ title => "Sedimentology of the Grès d'Annot Sandstone", paperId => 'p1' });
  @hits = fetch_hits("Gres d'Annot Formation", $s2b, xdd_returning());
  is(scalar(@hits), 1, 'unaccented query matches an accented hit');
}

# fetch_hits: a small edit-distance allowance absorbs a minor typo/OCR-style
# slip in the hit's own text.
{
  my $s2 = s2_returning({ title => 'The Aachan Formation of Belgium', paperId => 'p1' }); # 1-letter slip
  my @hits = fetch_hits('Aachen Formation', $s2, xdd_returning());
  is(scalar(@hits), 1, 'one-letter slip within the fuzzy threshold still matches');
}
{
  my $s2 = s2_returning({ title => 'The Hel Creek strata of Montana', paperId => 'p1' }); # dropped letter, 2 words
  my @hits = fetch_hits('Hell Creek Formation', $s2, xdd_returning());
  is(scalar(@hits), 1, 'fuzzy match works over a multi-word sliding window too');
}

# fetch_hits: the threshold is loose enough that "Aachenian"/"Aachen" (edit
# distance 3, one word 9 letters long) counts as a match too (2026-09-29
# user: "a name which is that close should count").
{
  my $s2 = s2_returning({ title => 'The Aachen Formation of Belgium', paperId => 'p1' });
  my @hits = fetch_hits('Aachenian Formation', $s2, xdd_returning());
  is(scalar(@hits), 1, '"Aachenian" search matches an "Aachen" hit within the looser threshold');
}

# fetch_hits: genuinely different names are still rejected -- the fuzzy
# tolerance doesn't blur real distinctions, and very short names get no
# fuzzy slop at all (even one edit could flip them into a different word).
{
  my $s2 = s2_returning({ title => 'A paper about the Berlin Formation', paperId => 'p1' });
  my @hits = fetch_hits('Aachen Formation', $s2, xdd_returning());
  is(scalar(@hits), 0, 'an unrelated name is still rejected despite fuzzy tolerance');
}
{
  my $s2 = s2_returning({ title => 'The Red Formation of the region', paperId => 'p1' });
  my @hits = fetch_hits('Bed Formation', $s2, xdd_returning());
  is(scalar(@hits), 0, 'very short names (<4 chars) get zero fuzzy tolerance');
}

# fetch_hits: a hit with no title AND no text at all has nothing to check
# against, so it's kept rather than filtered (judge_hit's own
# sufficient_context check is what handles that case, not this filter).
{
  my $s2 = s2_returning({ paperId => 'p1' });
  my @hits = fetch_hits('Foo Formation', $s2, xdd_returning());
  is(scalar(@hits), 1, 'a hit with no title/text is not filtered out');
}

# fetch_hits: logs a FILTER line only when the pre-filter actually dropped
# something.
{
  my $s2 = s2_returning(
    { title => 'The Foo Formation', paperId => 'p1' },
    { title => 'Something else entirely', paperId => 'p2' },
  );
  my $captured = '';
  {
    open(local *STDERR, '>', \$captured) or die "can't redirect STDERR: $!";
    fetch_hits('Foo Formation', $s2, xdd_returning(), stratn_no => 9, given_name => 'Foo');
  }
  like($captured, qr/FILTER stratn_no=9 name="Foo" fetched=2 kept=1/, 'FILTER line logged when hits are dropped');
}
{
  my $captured = '';
  {
    open(local *STDERR, '>', \$captured) or die "can't redirect STDERR: $!";
    fetch_hits('Foo Formation', s2_returning({ title => 'The Foo Formation', paperId => 'p1' }), xdd_returning());
  }
  unlike($captured, qr/FILTER/, 'no FILTER line when nothing was dropped');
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
  like($s2_url, qr/United\+States.*Maastrichtian|United%20States.*Maastrichtian/,
    'extra_terms reach the real s2_search call');
  like($xdd_url, qr/United%2CStates%2CMaastrichtian/,
    'extra_terms reach the real xdd_snippets call, comma-separated (2026-10-06)');
}

# fetch_doi_hits (2026-10-06): xDD-only, carries the doi param through, and
# applies the same name-presence pre-filter as fetch_hits.
{
  my $url;
  my $xdd = StratHTTP->new(sleep => sub {}, transport => sub { $url = $_[0];
    { status => 200, content => JSON::PP::encode_json({ success => { data =>
      [ { title => 'The Foo Formation', highlight => ['about Foo'] } ] } }) } });
  my @hits = fetch_doi_hits('Foo Formation', $xdd, doi => '10.1000/aaa,10.1000/bbb');
  is(scalar(@hits), 1, 'doi-restricted hit returned');
  is($hits[0]{source}, 'xdd');
  like($url, qr/doi=10\.1000%2Faaa%2C10\.1000%2Fbbb/, 'doi param reached xdd_snippets');
}

# fetch_doi_hits: no doi given -> empty list, no call made at all.
{
  my $called = 0;
  my $xdd = StratHTTP->new(sleep => sub {}, transport => sub { $called++;
    { status => 200, content => JSON::PP::encode_json({ success => { data => [] } }) } });
  my @hits = fetch_doi_hits('Foo Formation', $xdd);
  is(scalar(@hits), 0);
  is($called, 0, 'no doi -> no xDD call at all');
}

# fetch_doi_hits: the name-presence pre-filter still applies -- a hit that
# never mentions the name is dropped even though it came back under the
# right DOI (the cited paper might discuss several different units).
{
  my $xdd = StratHTTP->new(sleep => sub {}, transport => sub {
    { status => 200, content => JSON::PP::encode_json({ success => { data =>
      [ { title => 'Something unrelated', highlight => ['no mention here'] } ] } }) } });
  my @hits = fetch_doi_hits('Foo Formation', $xdd, doi => '10.1000/aaa');
  is(scalar(@hits), 0, 'hit with no trace of the name is filtered out');
}

# fetch_doi_hits: a failed xDD call does not die -- this is a shortcut, not
# the only chance to confirm the name, so a transient failure must just fall
# through to the ordinary pipeline rather than becoming pipeline_error.
{
  my @hits;
  eval { @hits = fetch_doi_hits('Foo Formation', down_http(), doi => '10.1000/aaa') };
  is($@, '', 'fetch_doi_hits does not die on a failed xDD call');
  is(scalar(@hits), 0);
}

done_testing;
