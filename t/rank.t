# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratRank qw(rank_name search_name);

is(rank_name($_->[0]), $_->[1], $_->[0]) for
  ['SGp','Supergroup'],['Gp','Group'],['SubGp','Subgroup'],
  ['Fm','Formation'],['Mbr','Member'],['Bed','Bed'],[' Fm ','Formation'];
is(rank_name('Xx'), undef, 'unknown code');
is(rank_name(undef), undef, 'undef');

is(search_name('Hell Creek', 'Formation'), 'Hell Creek Formation', 'rank appended for search');
is(search_name('Hell Creek', undef), 'Hell Creek', 'no rank_full -> bare name unchanged');
is(search_name('Hell Creek', ''), 'Hell Creek', 'empty rank_full -> bare name unchanged');
done_testing;
