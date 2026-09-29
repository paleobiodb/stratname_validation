package StratStep1;
# Written by Claude, under the guidance of Michael McClennen.
# Step 1: direct literature search-and-judge (plan Section 2 / Section 8).
# fetch_hits() runs the Semantic Scholar + xDD search; judge_hit() has the LLM
# read one hit and decide contextual appropriateness, the country hard filter,
# and rank usage, calling the lookup_age tool for any age mentioned rather than
# recalling a number from memory; verify_step1() aggregates hit judgments into a
# Valid call (or an "unconfirmed" result carrying whatever country-mismatched
# hits were seen, for a later Step 1b/Wrong-Country step to use -- not built
# here). One verified hit is enough (Section 8): the hit loop stops at the
# first confirming hit rather than surveying every candidate.
use strict; use warnings;
use List::Util qw(max min);
use JSON::PP;
use StratSources;
use StratAge;
use Exporter 'import';
our @EXPORT_OK = qw(fetch_hits judge_hit verify_step1);

# The structured-judgment schema (Section 7: JSON-mode/schema-constrained
# generation as the default line of defense against malformed output).
my $JUDGE_SCHEMA = {
  type       => 'object',
  properties => {
    sufficient_context => { type => 'boolean' },
    about_this_unit     => { type => 'boolean' },
    country_match        => { type => 'string', enum => ['given', 'other', 'none'] },
    country_mentioned    => { type => 'string' },
    rank_stated_in_hit   => { type => 'string' },
    notes                 => { type => 'string' },
  },
  required => [qw(sufficient_context about_this_unit country_match country_mentioned
                   rank_stated_in_hit notes)],
};

# fetch_hits($name, $s2_http, $xdd_http, s2_limit => 5, xdd_limit => 5,
#   stratn_no => $stratn_no, given_name => $given_name, extra_terms => [...]) ->
# list of normalized hits (StratSources shape), Semantic Scholar first, then
# xDD. `extra_terms` (e.g. country name, age interval -- built by
# StratSearch::hits_for_candidate) is passed straight through to both sources,
# which append it (plus their own standing "fossils" term) as extra unquoted
# keywords alongside the phrase-quoted name -- see StratSources for why.
# Logs one line to STDERR per call recording stratn_no, the row's given name,
# and the actual search term(s) used, including any extra_terms (S2 and xDD
# are always queried with the identical terms here, so one line covers both --
# per the user's own framing, 2026-09-28: "if the same terms are used to query
# both sources, only one line need be written"). `stratn_no`/`given_name` are
# optional (default to ''/the term itself) so direct/test callers that don't
# care about the log don't need to supply them. The standing "fossils" term
# itself is NOT repeated in the log line (same constant on every single call,
# not name-specific information worth logging).
# A failure on just ONE source is logged (warn) and doesn't stop the other from
# being tried -- a single name's search shouldn't abort a 27,000-name batch
# run over a one-source hiccup, AS LONG AS it still comes back with real hits.
# But an EMPTY result while at least one source failed (e.g. a sustained S2
# rate-limit outage exhausting StratHTTP's own retries) is NOT a legitimate
# "found nothing" result and must not be treated as one -- a failed source
# might well have had the hit that would have confirmed this name, so "no
# hits AND a source is down" isn't trustworthy as a genuine zero-hit search
# the way "no hits AND both sources actually ran" is. Silently returning an
# empty list here previously caused a run to misclassify every affected name
# as "Not found" instead of pipeline_error (caught live 2026-09-28: 171 names
# across 150 groups, stratc_no 6984-16939, all "Not found" with zero LLM
# calls, during a sustained S2 429 outage). Dies instead in that case, so
# this propagates through judge_hit/verify_step1 to StratPipeline's outer
# eval and becomes pipeline_error (Section 7: never a silent real
# classification). A genuine zero-hit result (both sources ran fine, neither
# found anything) still returns an empty list, same as before.
sub fetch_hits {
  my ($name, $s2_http, $xdd_http, %o) = @_;
  my $stratn_no   = $o{stratn_no} // '';
  my $given_name  = $o{given_name} // $name;
  my @extra_terms = @{ $o{extra_terms} || [] };
  my $logged_terms = join(' ', $name, @extra_terms);
  print STDERR "QUERY stratn_no=$stratn_no name=\"$given_name\" terms=\"$logged_terms\"\n";
  my (@hits, $s2_ok, $xdd_ok);
  my @s2 = eval { StratSources::s2_search($s2_http, $name, limit => $o{s2_limit} // 5, extra_terms => \@extra_terms) };
  if ($@) { warn "s2_search('$name') failed: $@" } else { $s2_ok = 1; push @hits, @s2 }
  my @xdd = eval { StratSources::xdd_snippets($xdd_http, $name, limit => $o{xdd_limit} // 5, extra_terms => \@extra_terms) };
  if ($@) { warn "xdd_snippets('$name') failed: $@" } else { $xdd_ok = 1; push @hits, @xdd }
  die "no hits for '$name' but at least one search source failed -- not a genuine "
    . "zero-hit result\n"
    unless @hits || ($s2_ok && $xdd_ok);
  return @hits;
}

sub _system_prompt {
  return
    "You are verifying whether one literature search result confirms a geological "
  . "stratigraphic unit. You will be given the unit's name, its given country, rank, "
  . "and age range in Ma, plus one candidate hit's bibliographic details and text. "
  . "Work through, in order: "
  . "(1) Is this hit genuinely about the named stratigraphic unit, not a coincidental "
  . "match with an unrelated place, person, or common phrase? "
  . "(2) Does the hit connect the unit to the given country -- directly, or via a "
  . "region, province, or geological basin known to belong to that country -- to a "
  . "DIFFERENT country, or does it not mention any country/location at all? "
  . "(3) If the hit states or implies an age for the unit, identify the MOST SPECIFIC "
  . "named interval(s) that apply, and call the lookup_age tool for each one to get "
  . "its real numeric range -- never state a numeric age from memory; always look it "
  . "up. Prefer a stage or epoch (e.g. \"Maastrichtian\", \"Danian\") over the broader "
  . "period or era that contains it (e.g. \"Cretaceous\", \"Paleogene\", \"Cenozoic\", "
  . "\"Mesozoic\"); only fall back to a broader name if the text genuinely gives you "
  . "nothing more specific to go on. If the hit gives a numeric age (in Ma) or "
  . "references a boundary (e.g. \"the K-Pg boundary\") without naming a stage, use "
  . "your own knowledge of the geologic time scale to work out which specific stage "
  . "that number or boundary falls in, and look up that stage -- do not settle for "
  . "the containing era just because the number technically falls within it. For "
  . "example, an age of about 100 Ma falls within the Albian stage, not merely the "
  . "broader \"Cretaceous\" period -- look up \"Albian\", not \"Cretaceous\". "
  . "(4) What rank word, if any, does the hit itself use for this unit (e.g. "
  . "\"Formation\", \"Member\", \"Group\")? Only report one if the hit is actually "
  . "explicit about it. "
  . "Use the lookup_age tool as needed, then give a brief plain-text summary of what "
  . "you found. Do not give a final structured answer yet -- you'll be asked for that "
  . "next.";
}

sub _hit_prompt {
  my ($hit, %c) = @_;
  my $terms = @{ $c{country_terms} || [] } ? join(', ', @{ $c{country_terms} }) : $c{country_name};
  my $rank_full = $c{rank_full} // '(unknown/uncoded rank)';
  return
    "Unit name: $c{name}\n"
  . "Given country: $c{country_name} (may also be described as: $terms)\n"
  . "Given rank: $rank_full\n"
  . "Given age range: $c{bottom} to $c{top} Ma (older/bottom bound $c{bottom}, "
  . "younger/top bound $c{top})\n\n"
  . "Candidate hit (source: " . ($hit->{source} // '?') . "):\n"
  . "Title: " . ($hit->{title} // '(no title)') . "\n"
  . "Venue: " . ($hit->{venue} // '?') . " (" . ($hit->{year} // '?') . ")\n"
  . "Text: " . ($hit->{text} // '(no abstract/snippet available)') . "\n\n"
  . "Analyze this hit now.";
}

sub _judgment_request {
  return
    "Based on everything above, respond with ONLY a JSON object (no other text) with "
  . "exactly these fields: sufficient_context (boolean -- was there enough text here "
  . "to judge confidently, or is it too sparse, e.g. a bare title with nothing else?), "
  . "about_this_unit (boolean), country_match (one of \"given\", \"other\", \"none\"), "
  . "country_mentioned (string -- the country or region the hit actually connects the "
  . "unit to, if country_match is not \"given\"; \"\" otherwise), rank_stated_in_hit "
  . "(string -- the exact rank word the hit uses for this unit, if explicit; \"\" if "
  . "none is stated), notes (string -- one brief sentence of reasoning).";
}

my @REQUIRED_JUDGMENT_FIELDS = qw(sufficient_context about_this_unit country_match
                                   country_mentioned rank_stated_in_hit notes);

sub _valid_judgment {
  my ($d) = @_;
  return 0 unless ref $d eq 'HASH';
  for my $f (@REQUIRED_JUDGMENT_FIELDS) { return 0 unless exists $d->{$f} }
  return 0 unless grep { ($d->{country_match} // '') eq $_ } qw(given other none);
  return 1;
}

# Asks for, validates, and (once) corrects the final structured judgment, per
# Section 7's two-layer defense: schema-constrained generation first, then a
# targeted corrective retry naming exactly what was wrong. A judgment that's
# still malformed after that gets pipeline_error => ... rather than silently
# defaulting to a real classification.
sub _final_judgment {
  my ($ollama, $transcript) = @_;
  my @msgs = (@$transcript, { role => 'user', content => _judgment_request() });
  for my $attempt (1, 2) {
    my $resp  = eval { $ollama->chat(\@msgs, undef, format => $JUDGE_SCHEMA) };
    if (my $err = $@) {
      return { pipeline_error => "judgment call failed: $err" } if $attempt == 2;
      push @msgs, { role => 'user', content => "That failed ($err). Please try again." };
      next;
    }
    my $content = $resp->{message}{content} // '';
    my $data    = eval { JSON::PP->new->utf8->decode($content) };
    if ($data && _valid_judgment($data)) {
      return { map { $_ => $data->{$_} } @REQUIRED_JUDGMENT_FIELDS };
    }
    return { pipeline_error => 'malformed judgment output after retry' } if $attempt == 2;
    push @msgs, { role => 'assistant', content => $content };
    push @msgs, { role => 'user', content =>
      "Your response was missing or had invalid fields. Respond again with ONLY a "
    . "JSON object with exactly these fields: sufficient_context (bool), "
    . "about_this_unit (bool), country_match (one of \"given\",\"other\",\"none\"), "
    . "country_mentioned (string, \"\" if not applicable), rank_stated_in_hit "
    . "(string, \"\" if none), notes (string)." };
  }
}

# judge_hit($ollama, $tool_schemas, $hit, %ctx) -> judgment hashref, or
# { pipeline_error => ... } (Section 7) if the LLM round trip never produced a
# usable result. %ctx: name, country_terms (arrayref), country_name, rank_full,
# bottom, top. On success also carries resolved_intervals: every lookup_age call
# made while judging this hit, code-authoritative (the tool's real DB answer),
# for the caller to compute the age tier from -- never trust a number the model
# states in its own prose.
sub judge_hit {
  my ($ollama, $tool_schemas, $hit, %ctx) = @_;
  my @msgs = (
    { role => 'system', content => _system_prompt() },
    { role => 'user',   content => _hit_prompt($hit, %ctx) },
  );
  my (@tool_log, @transcript);
  eval { $ollama->run(\@msgs, $tool_schemas, tool_log => \@tool_log, messages_out => \@transcript) };
  return { pipeline_error => "tool round failed: $@" } if $@;
  my $verdict = _final_judgment($ollama, \@transcript);
  return $verdict if $verdict->{pipeline_error};
  $verdict->{resolved_intervals} = [ map { $_->{result} } grep { $_->{tool} eq 'lookup_age' } @tool_log ];
  return $verdict;
}

# Combines every resolved (found) interval from a hit's judgment into one
# candidate age range -- bottom = oldest of all referenced intervals' bottom,
# top = youngest of all referenced intervals' top -- and runs it through
# StratAge's three-tier comparison. Deliberately the broadest reasonable
# reading when several intervals were referenced (e.g. "Turonian to
# Campanian"): finer within-interval qualifiers ("early"/"late") aren't
# resolvable from a stage name alone, and erring broad only risks an
# over-lenient tier, never a wrongly-rejected valid hit. No resolved interval
# at all (nothing stated, or every lookup missed) is neutral, not disqualifying
# (Section 2/Q17): returns tier => undef, not a die or a forced tier 3.
sub _age_tier {
  my ($db, $bottom, $top, $resolved) = @_;
  my @found = grep { $_->{found} } @$resolved;
  return { tier => undef } unless @found;
  my $hb = max map { $_->{bottom_age} } @found;
  my $ht = min map { $_->{top_age} } @found;
  return StratAge::age_tier($bottom, $top, $hb, $ht, period_of => sub { $db->period_of($_[0]) });
}

# verify_step1(name, cc, rank, bottom, top, hits, ollama, tools, db,
#   rank_mode => 'soft'|'strict' (default 'soft'; 'strict' is the multi-rank-row
#     case, Section 2 Step 1: a hit must attest this row's *exact* rank, not
#     just the name generally), max_hits => 8, country_name, country_terms,
#   stratn_no => $stratn_no)
# -> { status => 'valid', hit, age_tier, age_suspect, rank_stated_in_hit,
#      rank_correction_candidate, judged }
#    | { status => 'unconfirmed', country_mismatch => [...], judged => [...] }
# Stops at the first hit that clears the country hard filter, the age tier
# (anything but "clearly different"), and (in strict mode) the exact-rank check
# -- one verified hit is sufficient (Section 8). A country-mismatched but
# otherwise context-appropriate hit doesn't stop the search (a country-matching
# hit might still turn up), but is collected for a later step to judge Wrong
sub _log_judged {
  my ($stratn_no, $name, $judged, $status) = @_;
  print STDERR "JUDGE stratn_no=$stratn_no name=\"$name\" hits_judged="
    . scalar(@$judged) . " status=$status\n";
}

# Country vs. a coincidental homonym (that judgment, and the Step 1b retry
# before giving up, are out of this module's scope).
# Logs one JUDGE line to STDERR per call recording stratn_no (optional, blank
# if not given), the row's given name, how many hits were actually judged
# (i.e. how many judge_hit calls this invocation made -- the real cost driver,
# per the 2026-09-29 investigation into where LLM call volume goes), and the
# final status.
sub verify_step1 {
  my (%a) = @_;
  my ($name, $bottom, $top, $hits, $ollama, $tools, $db) =
    @a{qw(name bottom top hits ollama tools db)};
  my $rank_mode  = $a{rank_mode} // 'soft';
  my $max_hits   = $a{max_hits} // 8;
  my $stratn_no  = $a{stratn_no} // '';

  my @country_mismatch;
  my @rank_mismatch;
  my @judged;
  my $n = 0;
  for my $hit (@$hits) {
    last if $n++ >= $max_hits;
    my $j = judge_hit($ollama, $tools, $hit,
      name => $name, country_name => $a{country_name}, country_terms => $a{country_terms},
      rank_full => $a{rank_full}, bottom => $bottom, top => $top);
    push @judged, { hit => $hit, judgment => $j };
    next if $j->{pipeline_error};
    next unless $j->{sufficient_context} && $j->{about_this_unit};

    if ($j->{country_match} eq 'given') {
      my $tr   = _age_tier($db, $bottom, $top, $j->{resolved_intervals});
      my $tier = $tr->{tier};
      next if defined $tier && $tier == 3;  # clearly different -- doesn't confirm this hit
      if ($rank_mode eq 'strict') {
        my $stated = $j->{rank_stated_in_hit};
        my $ok = defined $stated && length $stated
              && defined $a{rank_full} && lc($stated) eq lc($a{rank_full});
        # Otherwise-good hit (country/age fine), just not at this row's exact
        # rank -- not a confirmation, but real evidence for Step 2c's fallback
        # (Section 2c: if no rank-sibling validates either, this reduces to the
        # singleton rank-correction case, which needs exactly this: what rank
        # the literature actually attests, and the hit that attests it).
        push @rank_mismatch, { rank_stated_in_hit => $stated, hit => $hit, age_tier => $tier }
          if !$ok && defined $stated && length $stated;
        next unless $ok;
      }
      my $rank_diff = defined $a{rank_full} && length($j->{rank_stated_in_hit} // '')
                    && lc($j->{rank_stated_in_hit}) ne lc($a{rank_full});
      _log_judged($stratn_no, $name, \@judged, 'valid');
      return {
        status                    => 'valid',
        hit                       => $hit,
        age_tier                  => $tier,
        age_suspect               => (defined $tier && $tier == 2) ? 1 : 0,
        rank_stated_in_hit        => $j->{rank_stated_in_hit},
        # Singleton-case candidate only (Section 1/Section 8): one hit's explicit,
        # differing rank statement is a signal worth surfacing, but the plan's own
        # bar ("solid, consistent evidence, not a single ambiguous signal") is
        # stronger than what one Step 1 hit alone can establish -- treat this as
        # something for the calling code / evaluation pass to corroborate, not an
        # automatic rank correction.
        rank_correction_candidate => ($rank_mode eq 'soft' && $rank_diff)
          ? $j->{rank_stated_in_hit} : undef,
        # Any mismatched-country hits seen on the way to this confirmation are
        # still worth keeping -- e.g. evidence for a legitimate cross-border
        # concept group -- even though this row itself is already Valid.
        country_mismatch => \@country_mismatch,
        rank_mismatch     => \@rank_mismatch,
        judged => \@judged,
      };
    }
    elsif ($j->{country_match} eq 'other') {
      # Carries the same age/rank evidence as a 'given' confirmation would, since
      # a later Wrong-Country step (Section 2/Q18-19) needs it to judge "same
      # unit, wrong country" vs. a coincidental homonym: a distinctive name with
      # rank/age consistent with the given values is more likely genuine.
      my $tr = _age_tier($db, $bottom, $top, $j->{resolved_intervals});
      push @country_mismatch, { country_mentioned => $j->{country_mentioned}, hit => $hit,
        age_tier => $tr->{tier}, rank_stated_in_hit => $j->{rank_stated_in_hit} };
    }
  }
  # If there WERE hits to look at but EVERY one failed to judge (e.g. a
  # sustained LLM/API outage -- caught live 2026-09-28: the account's Claude
  # credit balance ran out mid-run, so every judge_hit call died immediately
  # with a 400 from the API), that is NOT a genuine "looked at every hit and
  # none of them confirmed" result -- the judgment simply never happened, for
  # every hit, the same reason fetch_hits' "no hits AND a source failed" case
  # isn't trustworthy as a real zero-hit search. Silently falling through to
  # 'unconfirmed' here previously caused a run to misclassify every affected
  # name as "Not found" instead of pipeline_error, with zero token usage the
  # only symptom. Dies instead (matching fetch_hits' own convention), so this
  # propagates to StratPipeline's outer eval and becomes pipeline_error. A
  # partial failure (SOME hits judged fine, at least one genuinely didn't
  # confirm) is unaffected -- that's still a trustworthy 'unconfirmed'.
  if (@judged && !grep { !$_->{judgment}{pipeline_error} } @judged) {
    _log_judged($stratn_no, $name, \@judged, 'pipeline_error');
    die "every hit's judgment failed for '$name' (" . scalar(@judged) . " hit(s)) -- "
      . "not a genuine unconfirmed result: " . ($judged[0]{judgment}{pipeline_error} // '?') . "\n";
  }
  _log_judged($stratn_no, $name, \@judged, 'unconfirmed');
  return { status => 'unconfirmed', country_mismatch => \@country_mismatch,
           rank_mismatch => \@rank_mismatch, judged => \@judged };
}

1;
