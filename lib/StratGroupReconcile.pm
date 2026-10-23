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
#      already used for validity itself; also how a cross_border_rescue's own
#      confirming hit's differing rank reaches final_corrected_rank, since that
#      path also returns raw_status 'valid' -- 2026-10-23 fix, see
#      StratWrongCountry::determine_wrong_country).
#   2. raw_status 'wrong_country' -> Wrong Country, countries always documented
#      (Section 11 Q19 -- no bare-flag exception, unlike Misspelling/Invalid rank).
#      Also carries a rank_correction_candidate through to final_corrected_rank
#      exactly like Valid above (2026-10-23 fix: a hit confirming the same unit
#      in a neighboring country at a different rank used to produce no rank
#      signal at all).
#   3. raw_status 'pipeline_error' -> passed through untouched, for Phase 7's
#      manual review pass (Section 7 -- never silently become a real classification).
#   4. raw_status 'misspelling' (this row's OWN Step 1b-both-forms/Step 2 search
#      found a *different* spelling) -> Misspelling, always documented with the
#      correct spelling (`final_corrected_name`, 2026-10-09 user decision -- see
#      below).
#   4b. raw_status 'additional_name' (2026-10-22 user decision: Step 2 confirmed
#      a real, different legitimate name for this unit, not a misspelling of
#      it -- a cross-language TRANSLATION, a grammatical adjectival/genitive
#      place-name variant, or a different/missing rock-type word; see
#      StratStep2::verify_step2's %ADDITIONAL_NAME_SOURCE) -> Additional name,
#      documented the same way as Misspelling (`final_corrected_name` holds
#      the discovered name). The SAME three relationships are also checked
#      directly against concept-group siblings in the Step 2b rescue below
#      (`is_adjectival_variant`/`is_rocktype_variant`), since a sibling match
#      never goes through Step 2's own candidate categories at all.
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
use StratLang ();
use StratStep2 qw(is_rocktype_variant is_adjectival_variant);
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

# reconcile_group(\@raw, suffix_classes => [...]) -> \@raw, each element
# augmented with:
#   final_classification => 'Valid'|'Misspelling'|'Additional name'|
#                            'Invalid rank'|'Wrong country'|'Not found'|
#                            'pipeline_error'
#   final_corrected_name, final_corrected_rank, final_bibliographic_reference,
#   final_wrong_country, final_matched_sibling (informational)
# populated only where the classification calls for them. `suffix_classes`
# defaults to StratLang's own full list (StratStep2's $a{suffix_classes}//[]
# default is deliberately different -- a caller there may want the fast path
# OFF entirely by passing [] -- but this is a correctness check, not a speed
# shortcut, so it should never silently go missing just because a caller
# forgot to pass it through).
sub reconcile_group {
  my ($raw, %o) = @_;
  my $suffix_classes = $o{suffix_classes} // StratLang::suffix_classes();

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
      # 2026-10-23 user finding: the confirming hit's own stated rank, when it
      # differs from this row's given rank, used to be silently dropped --
      # same field/treatment as the plain 'valid' branch above, just also
      # applied here since Wrong Country previously never looked at rank at
      # all (StratWrongCountry::determine_wrong_country now computes this).
      $r->{final_corrected_rank} = $r->{rank_correction_candidate} if $r->{rank_correction_candidate};
      $r->{final_bibliographic_reference} = $r->{hit} if $r->{hit};
      next;
    }
    if ($status eq 'pipeline_error') {
      $r->{final_classification} = 'pipeline_error';
      next;
    }
    if ($status eq 'misspelling' || $status eq 'additional_name') {
      $r->{final_classification} = $status eq 'additional_name' ? 'Additional name' : 'Misspelling';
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
      # Same rocktype-variant rule StratStep2 applies on its own live-search
      # path (2026-10-22 user decision, real example #9242 "Hangenberg Kalk"/
      # sibling "Hangenberg Limestone"/sibling "Hangenberg Shale" -- same
      # base name, different or missing rock-type word -- "that should be an
      # additional name", superseding the narrower 2026-10-06
      # root_plus_rocktype-is-Valid verdict for the missing-vs-present case
      # alone). Checked here too because this branch can be reached for a
      # row Step 2 itself couldn't re-confirm live (e.g. a transient search
      # miss) even though a group sibling in this exact rock-type
      # relationship was independently confirmed by ITS OWN row -- the plain
      # edit-distance match just below has no idea a rock-type word is
      # different in kind from a real misspelling.
      my ($rocktype_sib) = grep { is_rocktype_variant($r->{name}, $_->{name}, $suffix_classes) } @diff_name_valid;
      if ($rocktype_sib) {
        # Citation IS shown here (unlike the old root_plus_rocktype verdict's
        # "nothing to correct" convention): Additional name states a real
        # discovered name, the same as the ordinary Misspelling rescue right
        # below it -- that sibling's own hit is this row's real evidence.
        $r->{final_classification}  = 'Additional name';
        $r->{final_corrected_name}  = $rocktype_sib->{name};
        $r->{final_matched_sibling} = $rocktype_sib->{name};
        $r->{final_bibliographic_reference} = $rocktype_sib->{hit} if $rocktype_sib->{hit};
        next;
      }
      # Adjectival-variant rule StratStep2 applies on its own live-search path
      # (2026-10-22 user decision, real examples #9084/#9873): a bare place
      # name and its own adjectival/genitive form ("Honsel"/"Honseler") are
      # both legitimate names for the same place, not a spelling error --
      # #9873 reaches here specifically because ITS OWN search never
      # confirmed either form, so the group-rescue fallback (not StratStep2's
      # own sibling loop) is what picks the closest match; checked before the
      # plain edit-distance pick below for the same reason as rocktype_sib
      # above, with the same citation treatment -- a discovered name is
      # stated and cited, same as the ordinary Misspelling rescue right
      # below it, that sibling's own hit being this row's real evidence.
      my ($adj_sib) = grep { is_adjectival_variant($r->{name}, $_->{name}) } @diff_name_valid;
      if ($adj_sib) {
        $r->{final_classification}  = 'Additional name';
        $r->{final_corrected_name}  = $adj_sib->{name};
        $r->{final_matched_sibling} = $adj_sib->{name};
        $r->{final_bibliographic_reference} = $adj_sib->{hit} if $adj_sib->{hit};
        next;
      }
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
