package StratRank;
# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(rank_name search_name %RANK_NAME);

our %RANK_NAME = (
  SGp => 'Supergroup', Gp => 'Group', SubGp => 'Subgroup',
  Fm => 'Formation', Mbr => 'Member', Bed => 'Bed',
);

# Full name for an input rank code; undef if unrecognized.
sub rank_name {
  my ($code) = @_;
  return undef unless defined $code;
  $code =~ s/^\s+|\s+$//g;
  return $RANK_NAME{$code};
}

# search_name($name, $rank_full) -> "$name $rank_full", or bare $name if no
# rank_full is available. Rank words are stripped from the input `name` (rank
# lives only in the `rank` column -- CLAUDE.md's "Input facts"), but the
# literature obviously writes "Hell Creek Formation", not bare "Hell Creek" --
# searching or judging the bare name alone would be markedly less specific.
# Use this to build the string handed to search/LLM-judgment; keep the bare
# `name` for anything that becomes an OUTPUT field (a corrected spelling,
# sibling-name matching), since output should match the dataset's own
# rank-stripped convention.
sub search_name {
  my ($name, $rank_full) = @_;
  return (defined $rank_full && length $rank_full) ? "$name $rank_full" : $name;
}

1;
