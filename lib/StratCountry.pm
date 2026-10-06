package StratCountry;
# Written by Claude, under the guidance of Michael McClennen.
# Static ISO-3166-1-ish table: code -> formal name, adjectival form, alternate names.
# Every code is its own "country" (GL is not folded into DK, etc.), per the plan.
# Patched (2026-09-24) against the live `pbdb.country_map` table -- the actual
# authoritative source for this dataset's `cc` values, and not quite plain
# ISO-3166: it uses UK (not GB) for the United Kingdom, and has seven ocean-basin
# pseudo-codes (O1-O7) for marine occurrences with no country. Confirmed only O2/
# O3/O4/O6 actually appear in strat_names_view (27 rows total) and don't need any
# special handling beyond having *an* entry (per user decision). Codes/names
# reconciled against country_map's 256 rows; adjectives/alternates are still
# hand-curated (country_map has neither) and were extended with country_map's
# own phrasing wherever it wasn't already covered by an existing alternate.
use strict; use warnings; use utf8;
use Exporter 'import';
our @EXPORT_OK = qw(country_info country_terms all_codes code_for_name);

my %C;
while (my $line = <DATA>) {
  chomp $line; next if $line =~ /^\s*(#|$)/;
  my ($cc, $name, $adj, $alt) = split /\|/, $line, 4;
  $C{$cc} = { cc => $cc, name => $name,
              adjective => (defined $adj && length $adj ? $adj : undef),
              alt => [ grep { length } split /;/, ($alt // '') ] };
}

sub all_codes { return sort keys %C }

# Info hash for a code (case-insensitive); undef if unknown.
sub country_info { my ($cc) = @_; return undef unless defined $cc; return $C{uc $cc} }

# List of strings a paper might use for this country (name, adjective, alternates),
# for the hard-filter prompt.
sub country_terms {
  my $i = country_info($_[0]) or return ();
  return ($i->{name}, (defined $i->{adjective} ? $i->{adjective} : ()), @{ $i->{alt} });
}

# code_for_name($text) -> the FIRST code whose name/adjective/alternates
# lenient-match $text (case-insensitive, exact or substring either
# direction -- same matching style already used by
# StratWrongCountry::cross_border_rescue, just against the whole table
# instead of a handful of siblings), or undef. For turning a free-text
# country name an LLM wrote (e.g. judge_wrong_country_hit's
# `country_mentioned`) back into a code, e.g. for a geological-neighbor
# lookup (2026-10-06).
sub code_for_name {
  my ($text) = @_;
  return undef unless defined $text && length $text;
  my $lc = lc $text;
  for my $cc (all_codes()) {
    for my $t (country_terms($cc)) {
      my $lt = lc $t;
      return $cc if $lt eq $lc || index($lc, $lt) >= 0 || index($lt, $lc) >= 0;
    }
  }
  return undef;
}

1;
__DATA__
AD|Andorra|Andorran
AE|United Arab Emirates|Emirati|UAE
AF|Afghanistan|Afghan
AG|Antigua and Barbuda|Antiguan
AI|Anguilla|Anguillan
AL|Albania|Albanian
AM|Armenia|Armenian
AO|Angola|Angolan
AQ|Antarctica|Antarctic|Antarctic Peninsula;East Antarctica;West Antarctica
AR|Argentina|Argentine|Argentinian
AS|American Samoa|
AT|Austria|Austrian
AU|Australia|Australian
AW|Aruba|Aruban
AX|Åland Islands|Ålandic|Aland Islands
AZ|Azerbaijan|Azerbaijani
BA|Bosnia and Herzegovina|Bosnian|Bosnia
BB|Barbados|Barbadian
BD|Bangladesh|Bangladeshi
BE|Belgium|Belgian
BF|Burkina Faso|Burkinabe
BG|Bulgaria|Bulgarian
BH|Bahrain|Bahraini
BI|Burundi|Burundian
BJ|Benin|Beninese
BL|Saint Barthélemy|
BM|Bermuda|Bermudian
BN|Brunei|Bruneian|Brunei Darussalam
BO|Bolivia|Bolivian
BQ|Bonaire, Sint Eustatius and Saba||Bonaire;Bonaire, Sint Eustatius, and Saba
BR|Brazil|Brazilian
BS|Bahamas|Bahamian
BT|Bhutan|Bhutanese
BV|Bouvet Island|
BW|Botswana|
BY|Belarus|Belarusian
BZ|Belize|Belizean
CA|Canada|Canadian
CC|Cocos (Keeling) Islands|
CD|Democratic Republic of the Congo|Congolese|DR Congo;Zaire;Congo-Kinshasa
CF|Central African Republic|Central African
CG|Congo|Congolese|Republic of the Congo;Congo-Brazzaville
CH|Switzerland|Swiss
CI|Côte d'Ivoire|Ivorian|Ivory Coast
CK|Cook Islands|
CL|Chile|Chilean
CM|Cameroon|Cameroonian
CN|China|Chinese
CO|Colombia|Colombian
CR|Costa Rica|Costa Rican
CU|Cuba|Cuban
CV|Cabo Verde|Cape Verdean|Cape Verde
CW|Curaçao|Curaçaoan|Curacao
CX|Christmas Island|
CY|Cyprus|Cypriot
CZ|Czechia|Czech|Czech Republic;Bohemia
DE|Germany|German
DJ|Djibouti|Djiboutian
DK|Denmark|Danish
DM|Dominica|
DO|Dominican Republic|Dominican
DZ|Algeria|Algerian
EC|Ecuador|Ecuadorian
EE|Estonia|Estonian
EG|Egypt|Egyptian
EH|Western Sahara|Sahrawi
ER|Eritrea|Eritrean
ES|Spain|Spanish
ET|Ethiopia|Ethiopian
FI|Finland|Finnish
FJ|Fiji|Fijian
FK|Falkland Islands|Falkland|Malvinas;Falkland Islands (Malvinas)
FM|Micronesia|Micronesian|Federated States of Micronesia;Micronesia, Federated States of
FO|Faroe Islands|Faroese|Faeroe Islands
FR|France|French
GA|Gabon|Gabonese
GB|United Kingdom|British|UK;Great Britain;Britain;England;Scotland;Wales;Northern Ireland;English;Scottish;Welsh
GD|Grenada|Grenadian
GE|Georgia|Georgian
GF|French Guiana|
GG|Guernsey|
GH|Ghana|Ghanaian
GI|Gibraltar|
GL|Greenland|Greenlandic
GM|Gambia|Gambian
GN|Guinea|Guinean
GP|Guadeloupe|
GQ|Equatorial Guinea|Equatoguinean
GR|Greece|Greek
GS|South Georgia and the South Sandwich Islands|
GT|Guatemala|Guatemalan
GU|Guam|
GW|Guinea-Bissau|
GY|Guyana|Guyanese
HK|Hong Kong|
HM|Heard Island and McDonald Islands|
HN|Honduras|Honduran
HR|Croatia|Croatian
HT|Haiti|Haitian
HU|Hungary|Hungarian
ID|Indonesia|Indonesian
IE|Ireland|Irish
IL|Israel|Israeli
IM|Isle of Man|Manx
IN|India|Indian
IO|British Indian Ocean Territory|
IQ|Iraq|Iraqi
IR|Iran|Iranian
IS|Iceland|Icelandic
IT|Italy|Italian
JE|Jersey|
JM|Jamaica|Jamaican
JO|Jordan|Jordanian
JP|Japan|Japanese
KE|Kenya|Kenyan
KG|Kyrgyzstan|Kyrgyz|Kirghizia
KH|Cambodia|Cambodian
KI|Kiribati|
KM|Comoros|Comorian
KN|Saint Kitts and Nevis|
KP|North Korea|North Korean|Democratic People's Republic of Korea
KR|South Korea|South Korean|Korea;Republic of Korea
KW|Kuwait|Kuwaiti
KY|Cayman Islands|Caymanian
KZ|Kazakhstan|Kazakh
LA|Laos|Lao|Lao People's Democratic Republic
LB|Lebanon|Lebanese
LC|Saint Lucia|
LI|Liechtenstein|
LK|Sri Lanka|Sri Lankan
LR|Liberia|Liberian
LS|Lesotho|
LT|Lithuania|Lithuanian
LU|Luxembourg|Luxembourgish|Luxemburg
LV|Latvia|Latvian
LY|Libya|Libyan
MA|Morocco|Moroccan
MC|Monaco|Monegasque
MD|Moldova|Moldovan|Moldavia
ME|Montenegro|Montenegrin
MF|Saint Martin (French part)||Saint Martin
MG|Madagascar|Malagasy
MH|Marshall Islands|Marshallese
MK|North Macedonia|Macedonian|Macedonia
ML|Mali|Malian
MM|Myanmar|Burmese|Burma
MN|Mongolia|Mongolian
MO|Macao|Macanese|Macau
MP|Northern Mariana Islands|
MQ|Martinique|
MR|Mauritania|Mauritanian
MS|Montserrat|
MT|Malta|Maltese
MU|Mauritius|Mauritian
MV|Maldives|Maldivian
MW|Malawi|Malawian
MX|Mexico|Mexican
MY|Malaysia|Malaysian
MZ|Mozambique|Mozambican
NA|Namibia|Namibian
NC|New Caledonia|
NE|Niger|Nigerien
NF|Norfolk Island|
NG|Nigeria|Nigerian
NI|Nicaragua|Nicaraguan
NL|Netherlands|Dutch|Holland
NO|Norway|Norwegian
NP|Nepal|Nepalese|Nepali
NR|Nauru|Nauruan
NU|Niue|
NZ|New Zealand|
O1|Arctic Ocean|
O2|North Atlantic|
O3|South Atlantic|
O4|North Pacific|
O5|South Pacific|
O6|Indian Ocean|
O7|Southern Ocean|
OM|Oman|Omani
PA|Panama|Panamanian
PE|Peru|Peruvian
PF|French Polynesia|
PG|Papua New Guinea|
PH|Philippines|Philippine|Filipino
PK|Pakistan|Pakistani
PL|Poland|Polish
PM|Saint Pierre and Miquelon|
PN|Pitcairn|
PR|Puerto Rico|Puerto Rican
PS|Palestine|Palestinian|West Bank;Gaza
PT|Portugal|Portuguese
PW|Palau|
PY|Paraguay|Paraguayan
QA|Qatar|Qatari
RE|Réunion|
RO|Romania|Romanian
RS|Serbia|Serbian
RU|Russia|Russian|Russian Federation;Siberia
RW|Rwanda|Rwandan
SA|Saudi Arabia|Saudi
SB|Solomon Islands|
SC|Seychelles|Seychellois
SD|Sudan|Sudanese
SE|Sweden|Swedish
SG|Singapore|Singaporean
SH|Saint Helena|
SI|Slovenia|Slovenian|Slovene
SJ|Svalbard and Jan Mayen|Svalbard|Spitsbergen
SK|Slovakia|Slovak
SL|Sierra Leone|
SM|San Marino|
SN|Senegal|Senegalese
SO|Somalia|Somali
SR|Suriname|Surinamese
SS|South Sudan|
ST|Sao Tome and Principe|
SV|El Salvador|Salvadoran
SX|Sint Maarten|
SY|Syria|Syrian
SZ|Eswatini|Swazi|Swaziland
TC|Turks and Caicos Islands|
TD|Chad|Chadian
TF|French Southern Territories|
TG|Togo|Togolese
TH|Thailand|Thai
TJ|Tajikistan|Tajik
TK|Tokelau|
TL|Timor-Leste|East Timorese|East Timor
TM|Turkmenistan|Turkmen
TN|Tunisia|Tunisian
TO|Tonga|Tongan
TR|Turkey|Turkish|Türkiye
TT|Trinidad and Tobago|
TV|Tuvalu|
TW|Taiwan|Taiwanese
TZ|Tanzania|Tanzanian
UA|Ukraine|Ukrainian
UK|United Kingdom|British|Great Britain;Britain;England;Scotland;Wales;Northern Ireland;English;Scottish;Welsh;GB
UG|Uganda|Ugandan
UM|United States Minor Outlying Islands|
US|United States|American|USA;U.S.;United States of America
UY|Uruguay|Uruguayan
UZ|Uzbekistan|Uzbek
VA|Vatican City||Holy See
VC|Saint Vincent and the Grenadines|
VE|Venezuela|Venezuelan
VG|British Virgin Islands||Virgin Islands, British
VI|U.S. Virgin Islands||Virgin Islands, U.S.
VN|Vietnam|Vietnamese|Viet Nam
VU|Vanuatu|
WF|Wallis and Futuna|
WS|Samoa|Samoan
YE|Yemen|Yemeni
YT|Mayotte|
ZA|South Africa|South African
ZM|Zambia|Zambian
ZW|Zimbabwe|Zimbabwean
# Not ISO 3166-1 officially, but a user-assigned code in common use.
XK|Kosovo|Kosovar
