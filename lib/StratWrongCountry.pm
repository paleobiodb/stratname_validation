package StratWrongCountry;
# Written by Claude, under the guidance of Michael McClennen.
# Wrong Country determination (plan Section 2 / Section 11 Q18-19). Runs once
# Step 1 (and, by the caller, Step 1b's retry) have been tried and produced
# country-mismatched hits but no country-matching confirmation -- i.e. against
# the `country_mismatch` list StratStep1::verify_step1 already collects.
#
# Three possible outcomes, checked in this order:
#   1. Cross-border rescue: the mismatched country matches a CONCEPT-GROUP
#      SIBLING's own given country -> not Wrong Country at all. This is better
#      read as confirming the sibling's country claim (a legitimate cross-
#      border concept group, Section 11 Q18) -- the row should instead get the
#      same group-based "assume valid" rescue Step 2b uses for thin-literature
#      spelling siblings. Deterministic, no LLM, checked first.
#   2. Genuine Wrong Country: the evidence leans toward "same real unit, wrong
#      country in the input" -- a distinctive name with rank/age consistent
#      with the given values, judged per mismatched hit, AND (2026-10-06 user
#      decision) the given country and the hit's mentioned country must
#      actually be GEOLOGICAL NEIGHBORS (land border, or maritime border +
#      same tectonic plate -- GeologicalNeighbors.pm's %neighbor, vendored
#      from a different project). A real stratigraphic unit can plausibly be
#      mis-attributed to a neighboring country by a data-entry error; it
#      can't plausibly straddle, say, Chile and Mongolia. An LLM judgment of
#      "same unit" that fails this geological check does NOT become Wrong
#      Country -- it's simply not counted as confirming evidence, so the
#      row falls through exactly like a genuine homonym rejection (toward Not
#      Found, same as outcome 3 below).
#   3. Coincidental homonym: discarded, contributes nothing (falls through
#      toward Not Found).
#
# Step 1's `about_this_unit` check already established that each collected
# hit is genuinely about *a* stratigraphic unit with this name -- what's still
# needed is the *stronger* judgment this section calls for: is it plausibly
# the SAME real-world unit, or a coincidental homonym that happens to share a
# common/generic name? That's a distinct, more targeted judgment per hit, not
# something the generic about_this_unit check already answers -- and unlike
# judge_hit, it needs no tool round: the age/rank evidence needed is already
# on each `country_mismatch` entry (StratStep1::verify_step1 computes it), so
# this is one format-constrained call per hit, not a multi-round tool dialogue.
use strict; use warnings;
use JSON::PP;
use StratCountry;
use GeologicalNeighbors qw(%neighbor);
use Exporter 'import';
our @EXPORT_OK = qw(cross_border_rescue judge_wrong_country_hit determine_wrong_country
                     are_geological_neighbors);

# _geo_code($cc) -> $cc translated from this dataset's own `cc` convention
# (StratCountry: pbdb.country_map, which uses "UK" not "GB" for the United
# Kingdom) to the genuine ISO 3166-1 alpha-2 code GeologicalNeighbors.pm's
# %neighbor is keyed by. Identity for every other code; GeologicalNeighbors
# itself is left untouched (vendored from a different project) rather than
# taught this dataset's one quirk.
my %GEO_CODE = (UK => 'GB');
sub _geo_code { my ($cc) = @_; return defined $cc ? ($GEO_CODE{uc $cc} // uc $cc) : undef }

# are_geological_neighbors($cc1, $cc2) -> true if the two given `cc` values
# (this dataset's own convention) are geological neighbors per
# GeologicalNeighbors' %neighbor (land border, or maritime border + same
# tectonic plate). False for any code %neighbor has no entry for at all --
# e.g. this dataset's XK (Kosovo, no ISO code -- GeologicalNeighbors omits
# disputed entities with none) or O1-O7 (ocean-basin pseudo-codes, not real
# countries) -- "no known adjacency data" is treated as "not a neighbor",
# the safer default per the 2026-10-06 user decision below.
sub are_geological_neighbors {
  my ($cc1, $cc2) = @_;
  return 0 unless defined $cc1 && defined $cc2;
  my ($g1, $g2) = (_geo_code($cc1), _geo_code($cc2));
  return $neighbor{$g1}{$g2} ? 1 : 0;
}

# _cross_border_match(\@mismatch, \@sibling_ccs) -> ($cc, $matched_entry) in
# list context, or () if nothing matches. Shared implementation behind the
# public cross_border_rescue (below, unchanged scalar-$cc contract so existing
# callers/tests are unaffected) and determine_wrong_country's own need for the
# matched mismatch entry's `hit` (2026-10-06: a bibliographic_reference
# citation for the resulting Valid row -- the row's own evidence for cross-
# border rescue IS that hit, so it should be shown whenever possible, same as
# everywhere else).
sub _cross_border_match {
  my ($mismatch, $sibling_ccs) = @_;
  for my $cc (@{ $sibling_ccs // [] }) {
    my @terms = StratCountry::country_terms($cc) or next;
    for my $m (@{ $mismatch // [] }) {
      my $mentioned = lc($m->{country_mentioned} // '');
      next unless length $mentioned;
      for my $t (@terms) {
        my $lt = lc $t;
        return ($cc, $m) if $lt eq $mentioned || index($mentioned, $lt) >= 0 || index($lt, $mentioned) >= 0;
      }
    }
  }
  return ();
}

# cross_border_rescue(\@country_mismatch, \@sibling_ccs) -> the sibling country
# code a mismatched hit's country corresponds to, or undef. Lenient
# case-insensitive match against each sibling's resolved name/adjective/
# alternates (StratCountry::country_terms) -- the same "region/adjective
# recognition" vocabulary already used for Step 1's own country hard filter.
sub cross_border_rescue {
  my ($cc) = _cross_border_match(@_);
  return $cc;
}

my $SAME_UNIT_SCHEMA = {
  type       => 'object',
  properties => { same_unit => { type => 'boolean' }, reasoning => { type => 'string' } },
  required   => [qw(same_unit reasoning)],
};

sub _wrong_country_prompt {
  my ($m, %c) = @_;
  my $age_desc = defined $m->{age_tier}
    ? "age tier $m->{age_tier}" . ($m->{age_tier} == 2 ? ' (suspect)' : ' (clean)')
    : 'no age evidence in this hit';
  my $rank_desc = length($m->{rank_stated_in_hit} // '')
    ? "stated rank: $m->{rank_stated_in_hit}" : 'rank not stated';
  return
    "The stratigraphic unit \"$c{name}\" (given rank: " . ($c{rank_full} // 'unknown')
  . ", given country: $c{given_country_name}, given age: $c{bottom}-$c{top} Ma) was not "
  . "confirmed in the literature for its given country. However, a hit was found for a "
  . "similarly-named unit connected to $m->{country_mentioned} instead: "
  . "\"$m->{hit}{title}\" ($m->{hit}{venue}, $m->{hit}{year}), $age_desc, $rank_desc.\n\n"
  . "Decide: is this PLAUSIBLY the SAME real-world stratigraphic unit, just entered with "
  . "the wrong country in the input -- or is it more likely a coincidental homonym, an "
  . "unrelated unit that happens to share a similar name in a different place? A rare, "
  . "distinctive name with rank and age consistent with the given values is more likely a "
  . "genuine wrong-country case; a common or generic-sounding name is more likely a "
  . "coincidental homonym.\n\n"
  . 'Respond with ONLY a JSON object: {"same_unit":true|false,"reasoning":"..."}.';
}

# Same rationale and value as StratStep1::$MAX_JUDGMENT_ATTEMPTS (kept as a
# separate constant per module rather than a shared import, since it's a
# small, independently-tunable value, not shared state).
our $MAX_LLM_ATTEMPTS = 3;

# judge_wrong_country_hit($ollama, $mismatch_entry, name=>, rank_full=>, bottom=>,
#   top=>, given_country_name=>) -> { same_unit => bool, reasoning => string }
#   | { pipeline_error => ... }
# Up to $MAX_LLM_ATTEMPTS - 1 corrective retries on malformed output (Section
# 7; raised from 1 to 2, 2026-09-29 -- see StratStep1 for why); still-
# malformed after every attempt is a distinct pipeline_error, never silently
# treated as same_unit=>false (which would silently discard real evidence) or
# true (which would silently fabricate a Wrong Country call).
sub judge_wrong_country_hit {
  my ($ollama, $m, %c) = @_;
  my @msgs = ({ role => 'user', content => _wrong_country_prompt($m, %c) });
  for my $attempt (1 .. $MAX_LLM_ATTEMPTS) {
    my $resp = eval { $ollama->chat(\@msgs, undef, format => $SAME_UNIT_SCHEMA) };
    unless ($@) {
      # Plain decode, not ->utf8 -- see StratStep1::_final_judgment for why.
      my $data = eval { JSON::PP->new->decode($resp->{message}{content} // '') };
      if ($data && exists $data->{same_unit}) {
        return { same_unit => ($data->{same_unit} ? 1 : 0), reasoning => $data->{reasoning} // '' };
      }
    }
    push @msgs, { role => 'user', content =>
      'Respond again with ONLY a JSON object: {"same_unit":true|false,"reasoning":"..."}.' };
  }
  return { pipeline_error => "malformed same_unit judgment after $MAX_LLM_ATTEMPTS attempts" };
}

# _rank_correction($rank_full, $stated) -> $stated if it's a real, differing
# rank statement, else undef. Same "one hit's explicit, differing rank
# statement is a signal worth surfacing" spirit as
# StratStep1::verify_step1's own rank_correction_candidate (Section 1/Section
# 8) -- computed here against a MISMATCHED-COUNTRY hit's own stated rank,
# since verify_step1's 'other'-country branch never applies any rank_mode
# logic at all (the country itself is already the discrepancy being
# resolved there, so it just records whatever rank the hit states,
# unconditionally).
sub _rank_correction {
  my ($rank_full, $stated) = @_;
  return undef unless defined $stated && length $stated;
  return undef unless defined $rank_full && length $rank_full;
  return undef if lc($stated) eq lc($rank_full);
  return $stated;
}

# determine_wrong_country(name, rank_full, bottom, top, given_country_name,
#   given_cc (this row's own given `cc`, for the geological-neighbor check
#   below -- `given_country_name` alone, a resolved display name, isn't a
#   lookup key %neighbor understands),
#   country_mismatch => [...] (from verify_step1), sibling_ccs => [...] (this
#   concept group's OTHER rows' own given `cc` values), ollama => $ollama)
# ->   { status => 'cross_border_rescue', matched_country => $cc, hit => $hit,
#        rank_correction_candidate => $rank|undef }
#    | { status => 'wrong_country', countries => [...], judged => [...], hit => $hit,
#        rank_correction_candidate => $rank|undef }
#    | { status => 'homonym', judged => [...] }
#    | { status => 'none' }   -- nothing to decide (no mismatched hits at all)
# `hit` (2026-10-06, both success cases) is the mismatched hit that actually
# established the result -- for cross_border_rescue, the one matching a
# sibling's country; for wrong_country, the FIRST geo-neighbor-confirmed one
# when more than one mismatch entry confirmed (same "one hit is enough"
# citation spirit used everywhere else in this pipeline) -- a
# bibliographic_reference citation for the caller, never used to decide
# anything. `rank_correction_candidate` (2026-10-23 user finding: a real gap,
# not a prior decision) is that SAME hit's own `rank_stated_in_hit`, when it
# differs from this row's given rank -- previously captured on the
# `country_mismatch` entry by verify_step1 but then silently dropped: a hit
# confirming the SAME unit in a neighboring country at a DIFFERENT rank used
# to come out as plain Valid (cross_border_rescue) or Wrong country
# (wrong_country) with no rank signal at all, even though the exact same
# single-hit evidence would have produced a rank_correction_candidate had the
# country matched. Deliberately tied to the SAME entry that backs `hit`
# (not independently chosen), so both pieces of documentation trace back to
# one piece of evidence rather than mixing two different hits.
sub determine_wrong_country {
  my (%a) = @_;
  my @mismatch = @{ $a{country_mismatch} // [] };
  return { status => 'none' } unless @mismatch;

  if (my ($cc, $m) = _cross_border_match(\@mismatch, $a{sibling_ccs} // [])) {
    return { status => 'cross_border_rescue', matched_country => $cc, hit => $m->{hit},
             rank_correction_candidate => _rank_correction($a{rank_full}, $m->{rank_stated_in_hit}) };
  }

  my (@confirmed, @judged, $first_entry);
  for my $m (@mismatch) {
    my $j = judge_wrong_country_hit($a{ollama}, $m,
      name => $a{name}, rank_full => $a{rank_full}, bottom => $a{bottom}, top => $a{top},
      given_country_name => $a{given_country_name});
    push @judged, { mismatch => $m, judgment => $j };
    next if $j->{pipeline_error} || !$j->{same_unit};
    # Geological-neighbor gate (2026-10-06 user decision): "same unit, wrong
    # country" is only plausible between actual geological neighbors -- an
    # LLM same_unit=>true that fails this is NOT counted as confirming
    # evidence (falls through toward Not Found, same as a homonym).
    my $mentioned_cc = StratCountry::code_for_name($m->{country_mentioned});
    next unless are_geological_neighbors($a{given_cc}, $mentioned_cc);
    push @confirmed, $m->{country_mentioned};
    $first_entry //= $m;
  }
  return { status => 'homonym', judged => \@judged } unless @confirmed;

  my %seen;
  my @countries = grep { !$seen{ lc $_ }++ } @confirmed;
  return { status => 'wrong_country', countries => \@countries, judged => \@judged, hit => $first_entry->{hit},
           rank_correction_candidate => _rank_correction($a{rank_full}, $first_entry->{rank_stated_in_hit}) };
}

1;
