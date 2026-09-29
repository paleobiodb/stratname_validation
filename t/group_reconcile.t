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

# Wrong country: always documented, no bare-flag exception (Q19) -- even
# alongside a Valid sibling in the same group.
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Formation', rank => 'Fm', raw_status => 'valid', hit => {} },
    { stratn_no => 2, name => 'Foo Fm',        rank => 'Fm', raw_status => 'wrong_country', countries => ['Germany'] },
  ]);
  is($raw->[1]{final_classification}, 'Wrong country');
  is_deeply($raw->[1]{final_wrong_country}, ['Germany']);
}

# pipeline_error passes through untouched, never a silent real classification
{
  my $raw = reconcile_group([{ stratn_no => 1, name => 'Foo', rank => 'Fm', raw_status => 'pipeline_error' }]);
  is($raw->[0]{final_classification}, 'pipeline_error');
}

# Misspelling (own Step 2 search found a different spelling): bare flag when a
# sibling is Valid, full doc when the row is effectively a singleton
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Formation', rank => 'Fm', raw_status => 'valid', hit => {} },
    { stratn_no => 2, name => 'Fooo Formation', rank => 'Fm', raw_status => 'misspelling',
      target => 'Foo Formation', citation => { title => 'from step2' } },
  ]);
  is($raw->[1]{final_classification}, 'Misspelling');
  is($raw->[1]{final_corrected_name}, undef, 'bare flag: sibling covers it');
  is($raw->[1]{final_bibliographic_reference}, undef);

  $raw = reconcile_group([
    { stratn_no => 1, name => 'Solo Formation', rank => 'Fm', raw_status => 'misspelling',
      target => 'Real Formation', citation => { title => 'from step2' } },
  ]);
  is($raw->[0]{final_classification}, 'Misspelling');
  is($raw->[0]{final_corrected_name}, 'Real Formation', 'singleton: correction target stated');
  is($raw->[0]{final_bibliographic_reference}{title}, 'from step2');
}

# unresolved, rescued by a Valid sibling's SPELLING (Step 2b main rule) -- bare flag
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Upper Visby', rank => 'Fm', raw_status => 'valid', hit => {} },
    { stratn_no => 2, name => 'Upper Visby Beds', rank => 'Fm', raw_status => 'unresolved' },
  ]);
  is($raw->[1]{final_classification}, 'Misspelling');
  is($raw->[1]{final_matched_sibling}, 'Upper Visby');
  is($raw->[1]{final_corrected_name}, undef, 'bare flag');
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
# SAME name validated -> Invalid rank, no doc (Step 2c / Q16)
{
  my $raw = reconcile_group([
    { stratn_no => 1, name => 'Foo Unit', rank => 'Fm',  raw_status => 'valid', hit => {} },
    { stratn_no => 2, name => 'Foo Unit', rank => 'Mbr', raw_status => 'unresolved', rank_mismatch => [] },
  ]);
  is($raw->[1]{final_classification}, 'Invalid rank');
  is($raw->[1]{final_corrected_name}, undef);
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
