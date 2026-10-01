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
#      with the given values, judged per mismatched hit.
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
use Exporter 'import';
our @EXPORT_OK = qw(cross_border_rescue judge_wrong_country_hit determine_wrong_country);

# cross_border_rescue(\@country_mismatch, \@sibling_ccs) -> the sibling country
# code a mismatched hit's country corresponds to, or undef. Lenient
# case-insensitive match against each sibling's resolved name/adjective/
# alternates (StratCountry::country_terms) -- the same "region/adjective
# recognition" vocabulary already used for Step 1's own country hard filter.
sub cross_border_rescue {
  my ($mismatch, $sibling_ccs) = @_;
  for my $cc (@{ $sibling_ccs // [] }) {
    my @terms = StratCountry::country_terms($cc) or next;
    for my $m (@{ $mismatch // [] }) {
      my $mentioned = lc($m->{country_mentioned} // '');
      next unless length $mentioned;
      for my $t (@terms) {
        my $lt = lc $t;
        return $cc if $lt eq $mentioned || index($mentioned, $lt) >= 0 || index($lt, $mentioned) >= 0;
      }
    }
  }
  return undef;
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

# determine_wrong_country(name, rank_full, bottom, top, given_country_name,
#   country_mismatch => [...] (from verify_step1), sibling_ccs => [...] (this
#   concept group's OTHER rows' own given `cc` values), ollama => $ollama)
# ->   { status => 'cross_border_rescue', matched_country => $cc }
#    | { status => 'wrong_country', countries => [...], judged => [...] }
#    | { status => 'homonym', judged => [...] }
#    | { status => 'none' }   -- nothing to decide (no mismatched hits at all)
sub determine_wrong_country {
  my (%a) = @_;
  my @mismatch = @{ $a{country_mismatch} // [] };
  return { status => 'none' } unless @mismatch;

  if (my $cc = cross_border_rescue(\@mismatch, $a{sibling_ccs} // [])) {
    return { status => 'cross_border_rescue', matched_country => $cc };
  }

  my (@confirmed, @judged);
  for my $m (@mismatch) {
    my $j = judge_wrong_country_hit($a{ollama}, $m,
      name => $a{name}, rank_full => $a{rank_full}, bottom => $a{bottom}, top => $a{top},
      given_country_name => $a{given_country_name});
    push @judged, { mismatch => $m, judgment => $j };
    push @confirmed, $m->{country_mentioned} if !$j->{pipeline_error} && $j->{same_unit};
  }
  return { status => 'homonym', judged => \@judged } unless @confirmed;

  my %seen;
  my @countries = grep { !$seen{ lc $_ }++ } @confirmed;
  return { status => 'wrong_country', countries => \@countries, judged => \@judged };
}

1;
