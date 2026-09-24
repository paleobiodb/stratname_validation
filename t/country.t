use strict; use warnings; use utf8;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratCountry qw(country_info country_terms all_codes);
binmode Test::More->builder->$_, ':utf8' for qw(output failure_output todo_output);

my @codes = all_codes();
is(scalar(grep { $_ ne 'XK' } @codes), 249, '249 ISO alpha-2 codes');
ok((grep { $_ eq 'XK' } @codes), 'XK extra present');
ok(!(grep { !/^[A-Z]{2}$/ } @codes), 'all codes well-formed');

is(country_info('fr')->{name}, 'France', 'case-insensitive');
is(country_info('FR')->{adjective}, 'French');
isnt(country_info('GL')->{name}, country_info('DK')->{name}, 'GL distinct from DK');
isnt(country_info('BM')->{name}, country_info('GB')->{name}, 'BM distinct from GB');
is(country_info('AQ')->{name}, 'Antarctica', 'AQ has its own entry');
ok(!defined country_info('AQ')->{adjective} || country_info('AQ')->{adjective} eq 'Antarctic', 'AQ adjective');
ok(!defined country_info('BW')->{adjective}, 'no adjective -> undef');
is(country_info('ZZ'), undef, 'unknown code');
is(country_info(undef), undef, 'undef code');

my @gb = country_terms('GB');
ok((grep { $_ eq 'England' } @gb) && (grep { $_ eq 'British' } @gb), 'GB terms include England/British');
ok(!(grep { $_ eq 'Denmark' } country_terms('GL')), 'GL terms do not include Denmark');
is(join('|', country_terms('BW')), 'Botswana', 'terms for no-adjective country');
done_testing;
