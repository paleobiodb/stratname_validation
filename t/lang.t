# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings; use utf8;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use StratLang qw(check_language find_positional_modifier suffix_classes);
binmode Test::More->builder->$_, ':utf8' for qw(output failure_output todo_output);

# [name, cc, expected class, expected lang (for NON_ENGLISH)]
my @cases = (
  ["Sables jaunes de Castell'arquato", 'IT', 'NON_ENGLISH', 'fr'],
  ['Calcaire grossier',                'FR', 'NON_ENGLISH', 'fr'],
  ["Marnes à Pholadomya",              'FR', 'NON_ENGLISH', 'fr'],
  ["Grès d'Annot",                     'FR', 'NON_ENGLISH', 'fr'],
  ['Calcaire de Beauce Formation',     'FR', 'NON_ENGLISH', 'fr'],
  ['Unterer Muschelkalk',              'DE', 'NON_ENGLISH', 'de'],
  ['Buntsandstein',                    'DE', 'NON_ENGLISH', 'de'],
  ['Posidonienschiefer',               'DE', 'NON_ENGLISH', 'de'],
  ['Hauptbuntsandstein-Formation',     'DE', 'NON_ENGLISH', 'de'],
  ['Weißer Jura',                      'DE', 'NON_ENGLISH', 'de'],
  ['Formación Arenas de Utrillas',     'ES', 'NON_ENGLISH', 'es'],
  ['Calizas de la Cuevas',             'ES', 'NON_ENGLISH', 'es'],
  ['Faluns de Touraine',               'FR', 'NON_ENGLISH', 'fr'],
  ['Upper Visby Beds',                 'SE', 'ENGLISH'],
  ['Upper Visby',                      'SE', 'ENGLISH'],
  ['Lower Bodenham Bone Bed',          'GB', 'ENGLISH'],
  ['Sierra de la Ventana Group',       'AR', 'ENGLISH_FOREIGN_PLACE'],
  ['Bolton Shale',                     'GB', 'ENGLISH'],
  ['Clayton Formation',                'US', 'ENGLISH'],
  ['Montmartre',                       'FR', 'SIMPLE'],
  ['Châteaudun',                       'FR', 'SIMPLE'],
  # --- additions after merging the dataset-derived term lists ---
  ["Formation de Bonneville",          "FR", "NON_ENGLISH", "fr"],   # word-order rule
  ["Lignites du Soissonnais",          "FR", "NON_ENGLISH", "fr"],   # shared word + order
  ["Soissonnais Lignite",              "FR", "SIMPLE"],
  ["Kimmeridge Marine Band",           "GB", "ENGLISH"],             # was mis-flagged fr
  ["Hythe Calcarenites",               "GB", "ENGLISH"],             # was mis-flagged fr
  ["Dogger Bank Formation",            "GB", "ENGLISH"],
  ["Bunter Pebble Beds",               "GB", "ENGLISH"],
  ["Congeria Beds",                    "AT", "ENGLISH"],
  ["Couches à Congeria",               "FR", "NON_ENGLISH", "fr"],
  ["Argille azzurre",                  "IT", "NON_ENGLISH", "it"],
  ["Calcari grigi",                    "IT", "NON_ENGLISH", "it"],
  ["Arenarie di Monte Cervarola",      "IT", "NON_ENGLISH", "it"],
  ["Pierre-melière de Brie",           "FR", "NON_ENGLISH", "fr"],
  ["Calcaires construits",             "FR", "NON_ENGLISH", "fr"],
  ["Capas rojas",                      "ES", "NON_ENGLISH", "es"],
  ["Wenlock Ls.",                      "GB", "ENGLISH"],
  ["St Bees Sandstone",                "GB", "ENGLISH"],
  ["Third Coal Seam",                  "GB", "ENGLISH"],
  ["El Paso Formation",                "US", "ENGLISH_FOREIGN_PLACE"],
  ["Røsnæs Clay",                      "DK", "ENGLISH"],
);

for my $c (@cases) {
  my ($name, $cc, $class, $lang) = @$c;
  my $r = check_language($name, cc => $cc);
  is($r->{class}, $class, "$name -> $class")
    or diag join ' ', @{ $r->{evidence} };
  is($r->{lang}, $lang, "  lang $lang") if $lang;
}

# function words only -> the foreign words are the place name; not translated
my $r;
for my $n ("Rio de la Plata", "Sierra de la Ventana", "Val di Non", "Monte del Lago") {
  $r = check_language($n);
  is($r->{class}, "ENGLISH_FOREIGN_PLACE", "$n -> ENGLISH_FOREIGN_PLACE");
  is($r->{needs_translation}, 0, "  ...not translated");
}
# tie-break still works when there IS lithology evidence shared by fr/es
$r = check_language("Marnes de la Plata", cc => "AR");
is($r->{class}, "NON_ENGLISH", "lithology + function words -> NON_ENGLISH");

# positional modifiers
my $m = find_positional_modifier('Upper Visby Beds');
is($m->{stripped}, 'Visby Beds', 'Upper prefix stripped');
$m = find_positional_modifier('Calcaire grossier supérieur', 'fr');
is_deeply([@$m{qw(modifier position stripped)}],
          ['supérieur', 'suffix', 'Calcaire grossier'], 'fr suffix modifier');
$m = find_positional_modifier('Unterer Muschelkalk', 'de');
is($m->{stripped}, 'Muschelkalk', 'de prefix modifier');
ok(!find_positional_modifier('Visby Beds'), 'no modifier');
ok(!find_positional_modifier('Upper'), 'modifier-only name is not stripped');

$r = check_language("Unnamed Formation");
is($r->{informal}, 1, "informal flag");
$r = check_language("Bracklesham Limstone");
is_deeply($r->{generic_typos}, [["Limstone","limestone"]], "generic typo reported");
$m = find_positional_modifier("Lowermost Visby Beds");
is($m->{stripped}, "Visby Beds", "Lowermost prefix");
$m = find_positional_modifier("Calcari grigi inferiori", "it");
is($m->{stripped}, "Calcari grigi", "it modifier");

# suffix_classes (Section 11 Q13): one non-empty class per language, drawn
# from the same %LEX generic-word lists used for the language check itself.
{
  my $classes = suffix_classes();
  is(scalar @$classes, 5, 'one class per language (en/fr/de/es/it)');
  ok(!(grep { !@$_ } @$classes), 'no empty classes');
  my ($en) = grep { grep { $_ eq 'formation' } @$_ } @$classes;
  ok($en, 'the en class contains rank/lithology words');
  ok((grep { $_ eq 'limestone' } @$en), 'e.g. limestone, per the plan\'s own Section 1 example');
  ok((grep { $_ eq 'bed' } @$en) && (grep { $_ eq 'beds' } @$en), 'both bed and beds present');
}

done_testing;
