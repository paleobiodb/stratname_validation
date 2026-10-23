# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratGroupReconcile qw(reconcile_group);

sub cls { my ($raw) = @_; my %by; $by{$_->{stratn_no}} = $_->{final_classification} for @$raw; return \%by }

# Valid passes through; a soft-mode rank_correction_candidate becomes a final
# corrected rank + citation, same evidentiary bar as validity itself.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Formation', rank => 'Fm', raw_status => 'valid',
      hit => { title => 'h1' }, rank_correction_candidate => 'Member' },
  ]);
  is($raw->[0]{final_classification}, 'Valid');
  is($raw->[0]{final_corrected_rank}, 'Member');
  is($raw->[0]{final_bibliographic_reference}{title}, 'h1');
}

# Plain Valid, no rank correction at all -- the citation is now shown
# regardless (2026-10-06 user decision: bibliographic_reference "whenever
# possible" for anything but Not found/pipeline_error, not just the narrower
# set of cases that happened to need one for some other documentation reason).
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Formation', rank => 'Fm', raw_status => 'valid', hit => { title => 'plain hit' } },
  ]);
  is($raw->[0]{final_classification}, 'Valid');
  is($raw->[0]{final_corrected_rank}, undef);
  is($raw->[0]{final_bibliographic_reference}{title}, 'plain hit');
}

# Valid with no hit at all (e.g. root-plus-rocktype or a known positional-
# modifier exception, neither of which ever searched) -- nothing to cite, and
# that's fine; the field is simply left unset, not an empty/undef placeholder.
{
  my $raw = reconcile_group([{ stratn_no => 1, name => 'Foo Bar', rank => 'Fm', raw_status => 'valid' }]);
  is($raw->[0]{final_classification}, 'Valid');
  is($raw->[0]{final_bibliographic_reference}, undef);
}

# Wrong country: always documented, no bare-flag exception (Q19) -- even
# alongside a Valid sibling in the same group. Also now carries a citation
# (the mismatched hit that established it) when one is available.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Formation', rank => 'Fm', raw_status => 'valid', hit => {} },
    { stratn_no => 2, name => 'Foo Fm',        rank => 'Fm', raw_status => 'wrong_country',
      countries => ['Germany'], hit => { title => 'the German hit' } },
  ]);
  is($raw->[1]{final_classification}, 'Wrong country');
  is_deeply($raw->[1]{final_wrong_country}, ['Germany']);
  is($raw->[1]{final_bibliographic_reference}{title}, 'the German hit');
}

# Wrong country whose confirming hit ALSO states a different rank than given
# -- 2026-10-23 user finding: this used to be silently dropped (Wrong Country
# carried no rank field at all); now final_corrected_rank is populated the
# same way the plain Valid branch already does.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Fm', rank => 'Fm', raw_status => 'wrong_country',
      countries => ['Germany'], hit => { title => 'the German hit' }, rank_correction_candidate => 'Mbr' },
  ]);
  is($raw->[0]{final_classification}, 'Wrong country');
  is($raw->[0]{final_corrected_rank}, 'Mbr', 'rank discrepancy from the confirming hit is no longer dropped');
}

# Cross-border rescue (raw_status 'valid' with a rank_correction_candidate,
# exactly like the plain given-country Valid case) -- same 2026-10-23 fix,
# reaching the SAME 'valid' branch above, so no dedicated code path was
# needed, just StratWrongCountry/StratPipeline actually populating the field.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Fm', rank => 'Fm', raw_status => 'valid',
      cross_border_rescue => 'DE', hit => { title => 'the German hit' }, rank_correction_candidate => 'Mbr' },
  ]);
  is($raw->[0]{final_classification}, 'Valid');
  is($raw->[0]{final_corrected_rank}, 'Mbr', 'rank discrepancy from the cross-border rescuing hit is no longer dropped');
}

# pipeline_error passes through untouched, never a silent real classification
{
  my $raw = reconcile_group([{ stratn_no => 1, name => 'Foo', rank => 'Fm', raw_status => 'pipeline_error' }]);
  is($raw->[0]{final_classification}, 'pipeline_error');
}

# Misspelling (own Step 2 search found a different spelling): the corrected
# name is ALWAYS stated (2026-10-09 user decision), regardless of whether a
# sibling in the group already happens to be Valid under that spelling.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Formation', rank => 'Fm', raw_status => 'valid', hit => {} },
    { stratn_no => 2, name => 'Fooo Formation', rank => 'Fm', raw_status => 'misspelling',
      target => 'Foo Formation', citation => { title => 'from step2' } },
  ]);
  is($raw->[1]{final_classification}, 'Misspelling');
  is($raw->[1]{final_corrected_name}, 'Foo Formation', 'correction always stated, even with a Valid sibling');
  is($raw->[1]{final_bibliographic_reference}{title}, 'from step2');

  $raw = reconcile_group([
    { stratn_no => 1, name => 'Solo Formation', rank => 'Fm', raw_status => 'misspelling',
      target => 'Real Formation', citation => { title => 'from step2' } },
  ]);
  is($raw->[0]{final_classification}, 'Misspelling');
  is($raw->[0]{final_corrected_name}, 'Real Formation', 'singleton: correction target stated');
  is($raw->[0]{final_bibliographic_reference}{title}, 'from step2');
}

# Additional name (own Step 2 search confirmed a translation of this name,
# not a misspelling of it, 2026-10-22 user decision): documented the same
# way Misspelling is -- the discovered name is always stated, with its
# citation -- but under its own distinct classification label.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Copper Shale', rank => 'Fm', raw_status => 'additional_name',
      target => 'Kupferschiefer', citation => { title => 'from step2 translation' } },
  ]);
  is($raw->[0]{final_classification}, 'Additional name');
  is($raw->[0]{final_corrected_name}, 'Kupferschiefer');
  is($raw->[0]{final_bibliographic_reference}{title}, 'from step2 translation');
}

# unresolved, rescued by a Valid sibling's SPELLING (Step 2b main rule) --
# the correct spelling is always stated (2026-10-09), even though it's just
# that sibling's own name within the same concept group; its citation is
# shown too (2026-10-06): that sibling's hit is this row's real evidence.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Upper Visby', rank => 'Fm', raw_status => 'valid',
      hit => { title => 'Visby hit' } },
    { stratn_no => 2, name => 'Upper Visbey', rank => 'Fm', raw_status => 'unresolved' },
  ]);
  is($raw->[1]{final_classification}, 'Misspelling');
  is($raw->[1]{final_matched_sibling}, 'Upper Visby');
  is($raw->[1]{final_corrected_name}, 'Upper Visby', 'correction always stated, even from a sibling in the same group');
  is($raw->[1]{final_bibliographic_reference}{title}, 'Visby hit', "cites the matched sibling's own hit");
}

# unresolved, rescued by a Valid sibling that's an ADJECTIVAL/GENITIVE
# VARIANT of this name ("Honsel"/"Honseler") -- this is NOT a misspelling
# (2026-10-22 user decision, real example #9873: own search never
# confirmed either form, so this group-rescue fallback -- not StratStep2's
# own live sibling search -- is what picks the match), it's Additional
# name, same citation convention as the ordinary Misspelling rescue above.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Honseler', rank => 'Fm', raw_status => 'valid',
      hit => { title => 'Honseler hit' } },
    { stratn_no => 2, name => 'Honsel', rank => 'Fm', raw_status => 'unresolved' },
  ]);
  is($raw->[1]{final_classification}, 'Additional name', 'adjectival variant rescue -> Additional name, not Misspelling');
  is($raw->[1]{final_matched_sibling}, 'Honseler');
  is($raw->[1]{final_corrected_name}, 'Honseler');
  is($raw->[1]{final_bibliographic_reference}{title}, 'Honseler hit', "cites the matched sibling's own hit");
}

# unresolved, rescued by a Valid sibling that's the same name plus a
# trailing rock-type word -- this is NOT a misspelling (Section 2/11 Q13
# extension), it's Additional name (2026-10-22 user decision, superseding
# the narrower 2026-10-06 "Valid, nothing to correct" verdict for this exact
# bare-vs-decorated shape -- real example #9242 "Hangenberg Kalk"/sibling
# "Hangenberg Limestone"/sibling "Hangenberg Shale"). Caught live,
# 2026-10-20: a real Germany sample run had "Adorf Bänderschiefer"
# (unresolved, confirmed sibling "Adorf" reached LATER in the same group)
# and "Dasberg Sandstone" (same shape vs. sibling "Dasberg") both wrongly
# landing here as Misspelling via plain edit distance, which has no idea a
# rock-type word is different in kind from a real misspelling.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Adorf', rank => 'Fm', raw_status => 'valid',
      hit => { title => 'Adorf hit' } },
    { stratn_no => 2, name => 'Adorf Shale', rank => 'Fm', raw_status => 'unresolved' },
  ]);
  is($raw->[1]{final_classification}, 'Additional name', 'root + trailing rock-type word vs. a confirmed bare sibling -> Additional name');
  is($raw->[1]{final_matched_sibling}, 'Adorf');
  is($raw->[1]{final_corrected_name}, 'Adorf', 'discovered name always stated, same as the ordinary Misspelling rescue');
  is($raw->[1]{final_bibliographic_reference}{title}, 'Adorf hit',
    "cites the matched sibling's own hit, unlike the superseded no-citation root_plus_rocktype verdict");
}

# unresolved, multiple Valid siblings -> closest by spelling picked (informational)
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Formation', rank => 'Fm', raw_status => 'valid', hit => {} },
    { stratn_no => 2, name => 'Zzz Unrelated', rank => 'Fm', raw_status => 'valid', hit => {} },
    { stratn_no => 3, name => 'Foo Fromation', rank => 'Fm', raw_status => 'unresolved' },
  ]);
  is($raw->[2]{final_matched_sibling}, 'Foo Formation', 'closer spelling wins over the unrelated one');
}

# unresolved, no valid sibling SPELLING, but a different-rank sibling of the
# SAME name validated -> Invalid rank (Step 2c / Q16), always stating the
# correct rank (2026-10-09 -- that sibling's own rank) and citing that
# sibling's own hit (2026-10-06) -- the evidence this row's rank is wrong IS
# the other rank's own confirming literature.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Unit', rank => 'Fm',  raw_status => 'valid', hit => { title => 'Fm hit' } },
    { stratn_no => 2, name => 'Foo Unit', rank => 'Mbr', raw_status => 'unresolved', rank_mismatch => [] },
  ]);
  is($raw->[1]{final_classification}, 'Invalid rank');
  is($raw->[1]{final_corrected_rank}, 'Fm', 'correct rank always stated, even from a sibling in the same group');
  is($raw->[1]{final_bibliographic_reference}{title}, 'Fm hit');
  is($raw->[1]{final_corrected_name}, undef, 'only the rank is corrected here, not the name');
}

# unresolved, SAME name independently Valid at MORE THAN ONE other rank --
# both are genuinely confirmed (rank_mode=>'strict' verifies each rank's own
# row against its own evidence; nothing assumes only one rank can be
# correct), so Invalid rank must list every one of them rather than
# silently picking just the first found (2026-10-09 user correction).
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Unit', rank => 'Fm',  raw_status => 'valid', hit => { title => 'Fm hit' } },
    { stratn_no => 2, name => 'Foo Unit', rank => 'Mbr', raw_status => 'valid', hit => { title => 'Mbr hit' } },
    { stratn_no => 3, name => 'Foo Unit', rank => 'Gp',  raw_status => 'unresolved', rank_mismatch => [] },
  ]);
  is($raw->[0]{final_classification}, 'Valid', 'first rank independently confirmed');
  is($raw->[1]{final_classification}, 'Valid', 'second rank ALSO independently confirmed -- not suppressed');
  is($raw->[2]{final_classification}, 'Invalid rank');
  is($raw->[2]{final_corrected_rank}, 'Fm;Mbr', 'both valid ranks listed, not just the first');
}

# unresolved, multi-rank name but NEITHER rank-row validated, yet a strict-mode
# near-miss was recorded -> singleton rank-correction fallback: Valid, corrected
# rank + citation (Section 2c's second branch)
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Unit', rank => 'Fm',  raw_status => 'unresolved', rank_mismatch => [] },
    { stratn_no => 2, name => 'Foo Unit', rank => 'Mbr', raw_status => 'unresolved',
      rank_mismatch => [{ rank_stated_in_hit => 'Formation', hit => { title => 'near-miss hit' } }] },
  ]);
  is($raw->[0]{final_classification}, 'Not found', 'no rescue available for this one');
  is($raw->[1]{final_classification}, 'Valid', 'rank_mismatch evidence rescues the other');
  is($raw->[1]{final_corrected_rank}, 'Formation');
  is($raw->[1]{final_bibliographic_reference}{title}, 'near-miss hit');
}

# unresolved, nothing rescues it at all -> Not found
{
  my $raw = reconcile_group([{ stratn_no => 1, name => 'Nobody Knows This', rank => 'Fm', raw_status => 'unresolved' }]);
  is($raw->[0]{final_classification}, 'Not found');
}

done_testing;
