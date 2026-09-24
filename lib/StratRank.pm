package StratRank;
use strict; use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(rank_name %RANK_NAME);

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

1;
