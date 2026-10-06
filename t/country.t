# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings; use utf8;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratCountry qw(country_info country_terms all_codes code_for_name);
binmode Test::More->builder->$_, ':utf8' for qw(output failure_output todo_output);

my @codes = all_codes();
is(scalar(grep { $_ ne 'XK' && $_ ne 'UK' && !/^O[1-7]$/ } @codes), 249, '249 ISO alpha-2 codes');
ok((grep { $_ eq 'XK' } @codes), 'XK extra present');
ok((grep { $_ eq 'UK' } @codes), 'UK present (pbdb.country_map uses UK, not GB)');
is(scalar(grep { /^O[1-7]$/ } @codes), 7, 'seven ocean-basin pseudo-codes present');
ok(!(grep { !/^([A-Z]{2}|O[1-7])$/ } @codes), 'all codes well-formed');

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

# pbdb.country_map reconciliation (2026-09-24)
is(country_info('UK')->{name}, 'United Kingdom', 'UK resolves (the code actually used in strat_names_view)');
is(country_info('UK')->{adjective}, 'British');
ok((grep { $_ eq 'GB' } country_terms('UK')), 'UK terms include GB itself');
is(country_info('O2')->{name}, 'North Atlantic', 'ocean-basin pseudo-code resolves to something, not undef');
ok((grep { $_ eq 'Ivory Coast' } country_terms('CI')), 'literature-common name present (Cote d\'Ivoire -> Ivory Coast)');
ok((grep { $_ eq 'Congo-Kinshasa' } country_terms('CD')), 'country_map phrasing added as an alias, not a replacement');

# code_for_name (2026-10-06, for the geological-neighbor Wrong Country gate)
is(code_for_name('Germany'), 'DE', 'exact name -> code');
is(code_for_name('germany'), 'DE', 'case-insensitive');
is(code_for_name('German'), 'DE', 'adjective -> code');
is(code_for_name('Bavaria, Germany'), 'DE', 'lenient substring match, same style as cross_border_rescue');
is(code_for_name('Nonexistentia'), undef, 'no match -> undef');
is(code_for_name(undef), undef, 'undef -> undef');
is(code_for_name(''), undef, 'empty string -> undef');
done_testing;
