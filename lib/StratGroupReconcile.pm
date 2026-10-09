package StratGroupReconcile;
# Written by Claude, under the guidance of Michael McClennen.
# Step 2b/2c: concept-group fallback and the final documentation decision
# (plan Section 2 / Section 4), run once every member of a concept group has
# been independently processed. A pure function over one group's buffered raw
# per-name results -- no search, no LLM, no DB -- everything it needs was
# already gathered by StratPipeline::process_name for each member.
#
# Per name, in order:
#   1. raw_status 'valid'   -> Valid (carrying a soft-mode rank_correction_candidate
#      through as a final corrected rank + citation, same "one hit is enough" bar
#      already used for validity itself).
#   2. raw_status 'wrong_country' -> Wrong Country, countries always documented
#      (Section 11 Q19 -- no bare-flag exception, unlike Misspelling/Invalid rank).
#   3. raw_status 'pipeline_error' -> passed through untouched, for Phase 7's
#      manual review pass (Section 7 -- never silently become a real classification).
#   4. raw_status 'misspelling' (this row's OWN Step 1b-both-forms/Step 2 search
#      found a *different* spelling) -> Misspelling, always documented with the
#      correct spelling (`final_corrected_name`, 2026-10-09 user decision -- see
#      below).
#   5. raw_status 'unresolved' -> Step 2b's main rescue: if ANY name in the group
#      is finally Valid, this one is a Misspelling of it, the correct spelling
#      being that sibling's own name. Otherwise Step 2c: if this name has a
#      sibling row at a DIFFERENT rank that validated at its own rank, this row
#      is Invalid rank, the correct rank(s) being that sibling's own rank --
#      more than one OTHER rank can genuinely be independently Valid at once
#      (rank_mode=>'strict' verifies each rank's own row against its own
#      literature evidence, so nothing assumes only one rank can be correct
#      for a given name; 2026-10-09 user correction: list every one of them,
#      not just the first found). If neither rescue applies but a
#      strict-mode near-miss was recorded (StratStep1's `rank_mismatch` --
#      country/age fine, just not this exact rank, and no rank-sibling
#      validated either), that reduces to the singleton rank-correction case
#      (Section 1/2c): Valid, with the literature-attested rank. Otherwise:
#      Not found.
#
# **Always document the correction (2026-10-09 user decision):** `final_corrected_name`
# (Misspelling), `final_corrected_rank` (Invalid rank), and `final_wrong_country`
# (Wrong country, already always populated -- Section 11 Q19 never had a bare-flag
# exception to begin with) are now populated unconditionally whenever the
# classification calls for them, including the Step 2b/2c group-rescue cases where
# the correct spelling/rank is simply a SIBLING ROW's own name/rank within the same
# concept group -- previously a "bare flag" (no restated correction) specifically
# because the sibling row already shows it in the same output file, which read as
# redundant but made the CSV harder to scan row-by-row. `final_matched_sibling` is
# kept alongside `final_corrected_name` in the Step 2b case, purely informational
# (which sibling the correction came from, not a second source of truth).
# `bibliographic_reference` (2026-10-06 user decision: populate it "whenever
# possible" for every classification EXCEPT Not found/pipeline_error) is handled
# independently of the corrected-name/rank fields above -- a citation is shown
# whenever the underlying raw result actually carries a `hit`, regardless of
# whether this is the own-search or sibling-rescue case.
use strict; use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(reconcile_group);

sub _norm { my ($s) = @_; $s = lc($s // ''); $s =~ s/\s+/ /g; $s =~ s/^\s+|\s+$//g; return $s }

# Plain Levenshtein distance -- used only to pick which confirmed-valid sibling
# is the closest spelling match when more than one exists (Section 2b); that
# sibling's own name becomes `final_corrected_name` (2026-10-09 user decision --
# always document the correction, even when it's just another row in the same
# concept group).
sub _min3 { my ($x, $y, $z) = @_; my $m = $x; $m = $y if $y < $m; $m = $z if $z < $m; return $m }

# Deliberately not named $a/$b: those are Perl's magic sort-comparator
# globals, and a lexical `my $a`/`my $b` here would shadow them for any sort{}
# block elsewhere in this file's call stack, silently breaking it.
sub _edit_distance {
  my ($s1, $s2) = @_;
  my @c1 = split //, $s1; my @c2 = split //, $s2;
  my @d = (0 .. @c2);
  for my $i (1 .. @c1) {
    my @nd = ($i);
    for my $j (1 .. @c2) {
      $nd[$j] = $c1[$i - 1] eq $c2[$j - 1] ? $d[$j - 1]
              : 1 + _min3($d[$j], $nd[$j - 1], $d[$j - 1]);
    }
    @d = @nd;
  }
  return $d[-1];
}

sub _closest_by_name {
  my ($name, $candidates) = @_;
  my @sorted = sort { _edit_distance(lc $name, lc $a->{name}) <=> _edit_distance(lc $name, lc $b->{name}) }
               @$candidates;
  return $sorted[0];
}

# reconcile_group(\@raw) -> \@raw, each element augmented with:
#   final_classification => 'Valid'|'Misspelling'|'Invalid rank'|'Wrong country'|
#                            'Not found'|'pipeline_error'
#   final_corrected_name, final_corrected_rank, final_bibliographic_reference,
#   final_wrong_country, final_matched_sibling (informational)
# populated only where the classification calls for them.
sub reconcile_group {
  my ($raw) = @_;

  my @valid_siblings = grep { $_->{raw_status} eq 'valid' } @$raw;

  for my $r (@$raw) {
    my $status = $r->{raw_status};

    if ($status eq 'valid') {
      $r->{final_classification} = 'Valid';
      $r->{final_corrected_rank} = $r->{rank_correction_candidate} if $r->{rank_correction_candidate};
      $r->{final_bibliographic_reference} = $r->{hit} if $r->{hit};
      next;
    }
    if ($status eq 'wrong_country') {
      $r->{final_classification} = 'Wrong country';
      $r->{final_wrong_country}  = $r->{countries};
      $r->{final_bibliographic_reference} = $r->{hit} if $r->{hit};
      next;
    }
    if ($status eq 'pipeline_error') {
      $r->{final_classification} = 'pipeline_error';
      next;
    }
    if ($status eq 'misspelling') {
      $r->{final_classification} = 'Misspelling';
      $r->{final_corrected_name} = $r->{target};
      $r->{final_bibliographic_reference} = $r->{citation} if $r->{citation};
      next;
    }

    # raw_status eq 'unresolved'. Step 2b's spelling rescue is about a
    # DIFFERENT-named sibling (e.g. "Upper Visby" rescuing "Upper Visby
    # Beds") -- a Valid row sharing this row's own exact name at a different
    # rank is Step 2c's territory instead, checked next.
    my $norm_name = _norm($r->{name});
    my @diff_name_valid = grep { _norm($_->{name}) ne $norm_name } @valid_siblings;
    if (@diff_name_valid) {
      my $matched = _closest_by_name($r->{name}, \@diff_name_valid);
      $r->{final_classification}  = 'Misspelling';
      $r->{final_corrected_name}  = $matched->{name};
      $r->{final_matched_sibling} = $matched->{name};
      $r->{final_bibliographic_reference} = $matched->{hit} if $matched->{hit};
      next;
    }
    my @rank_siblings = grep { _norm($_->{name}) eq $norm_name && $_->{rank} ne $r->{rank} } @valid_siblings;
    if (@rank_siblings) {
      $r->{final_classification} = 'Invalid rank';
      # More than one OTHER rank can genuinely be independently Valid for the
      # same name (rank_mode=>'strict' verifies each rank's own row against
      # its own literature evidence -- nothing here assumes only one rank can
      # be correct). Picking just the first one silently (2026-10-09 user
      # correction) would hide that ambiguity; list every distinct valid rank
      # instead, semicolon-joined -- the same multi-value convention
      # final_wrong_country already uses.
      my %seen_rank;
      my @distinct_ranks = grep { !$seen_rank{$_}++ } map { $_->{rank} } @rank_siblings;
      $r->{final_corrected_rank} = join(';', @distinct_ranks);
      $r->{final_bibliographic_reference} = $rank_siblings[0]{hit} if $rank_siblings[0]{hit};
      next;
    }
    if ($r->{rank_mismatch} && @{ $r->{rank_mismatch} }) {
      my $rm = $r->{rank_mismatch}[0];
      $r->{final_classification}          = 'Valid';
      $r->{final_corrected_rank}          = $rm->{rank_stated_in_hit};
      $r->{final_bibliographic_reference} = $rm->{hit} if $rm->{hit};
      next;
    }
    $r->{final_classification} = 'Not found';
  }
  return $raw;
}

1;
