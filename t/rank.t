use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratRank qw(rank_name);

is(rank_name($_->[0]), $_->[1], $_->[0]) for
  ['SGp','Supergroup'],['Gp','Group'],['SubGp','Subgroup'],
  ['Fm','Formation'],['Mbr','Member'],['Bed','Bed'],[' Fm ','Formation'];
is(rank_name('Xx'), undef, 'unknown code');
is(rank_name(undef), undef, 'undef');
done_testing;
