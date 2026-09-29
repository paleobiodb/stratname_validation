package StratLang;
# Written by Claude, under the guidance of Michael McClennen.

# Per-name language check for stratigraphic names (Phase 2).
#
# Question answered: "does this name contain grammatical structure in a
# non-English language?"  -- decided from the name's own text, never from
# the country code.  The country code is used ONLY to break a tie between
# candidate non-English languages (e.g. a name whose only evidence is "de la",
# which is both French and Spanish).
#
# Evidence types (per language):
#   generic   - lithology / rank / unit words ("sables", "Schichten", "calizas")  weight 3
#   adj       - colour / position adjectives ("jaunes", "Oberer", "rojas")        weight 2
#   compound  - German compound suffixes ("Buntsandstein", "Opalinuston-")        weight 3
#   func      - function words / articles / elisions ("de", "du", "der", "los")   weight 1
#   char      - language-typical letters (ß, ñ, ç, è ...)                         weight 0.5-2
#   order     - generic word + Romance function word ("Formation de X")        weight 2
#   null      - English positional/ordinal/placeholder words ("base", "third") weight 1
# Only generic/adj/compound/order evidence can make a name NON_ENGLISH.  Function
# words alone mean a foreign PLACE NAME (not translated); letters alone
# never do, because diacritics routinely occur in untranslated place names.

use strict;
use warnings;
use utf8;
use Unicode::Normalize qw(NFD NFC);
use Exporter 'import';

our @EXPORT_OK = qw(check_language find_positional_modifier fold suffix_classes %GENERIC_TYPO);
our $VERSION   = '0.1';

my %W = (generic => 3, adj => 2, compound => 3, order => 2, func => 1, null => 1);

# ---------------------------------------------------------------------------
# Lexicons.  All entries are case-folded and accent-stripped (see fold()).
# Extend freely: these lists are the main tuning knob for Phase 2.
# ---------------------------------------------------------------------------
# Sources: original hand-built lists, merged with the user-supplied
# %is_rock_type / %is_null terms extracted from the actual dataset.
# The user's 1/2/3 codes were split per language here:
#   1 (English or German)  -> en, except German words -> de
#   2 (French or Spanish)  -> fr / es, plus Italian (it) and one Catalan word
#   3 (both)               -> 'shared' (identical in English and French)
my %LEX = (
  en => {
    generic => [qw(
      formation formations member members group groups subgroup supergroup
      bed beds band bands limestone limestones sandstone sandstones shale
      shales mudstone mudstones siltstone siltstones claystone claystones
      clay clays marl marls marlstone chalk chalks coal coals coalbearing
      conglomerate conglomerates dolomite dolomites dolostone dolostones
      sand sands qsand gravel gravels grit grits series complex complexes
      measure measures flag flags flagstone flagstones slate slates schist
      schists quartzite quartzites tuff tuffs volcanics volcaniclastic
      volcaniclastics lava lavas ironstone ironstones iron ore ores
      sequence sequences succession successions unit units horizon horizons
      seam seams till drift breccia breccias argillite argillites greywacke
      greywackes graywacke evaporites oolite oolites rag rags rock rocks
      stone stones waterstone waterstones marble marbles basalt basalts
      mudrock mudrocks boulder chert cherts crag crags suite suites subsuite
      subsuites svita facies facie cycle cyclothem arkose ash ashes
      calcarenite calcarenites calcilutite calcilutites calcirudite
      calcirudites carbonate carbonates lutite lutites diatomite diatomites
      coquina coquinas greensand greensands phonolite phonolites pyrite
      pyrites radiolarite radiolarites reef reefs shellbed shellbeds silt
      silts stage stages zone equivalent equivalents quarry quarries range
      chine porcelain pebble pebbles mollusc mollusk
      ls ss sh
      formtation limesetone limstone siltsone chalke
    )],
    adj => [qw(
      upper middle lower uppermost lowermost basal red grey gray white black
      green yellow brown blue mottled variegated massive marine calcareous
      calciferous conglomeratic dolomitic fossiliferous pebbly silty marly
      platy disrupted phosphatic spathic tuffaceous volcanic radiolaridic
    )],
    # "null" terms: neither lithology nor proper noun.  Evidence of English,
    # but not strong enough on their own to override foreign grammar.
    null => [qw(
      base top bottom all first second third fourth fifth sixth seventh
      eighth ninth tenth st nd rd th no alpha beta division divisions local
      level levels layer layers part parts subsequence subsequences section
      sections subunit subunits unknown unnamed indeterminate informal
      undifferentiated sub zones re
    )],
    func => [qw(of the and)],
  },
  # Same spelling in English and French: never evidence for either side by
  # itself, but can take part in the word-order rule below.
  shared => {
    generic => [qw(gypsum gypsums lignite lignites phosphorite phosphorites)],
  },
  fr => {
    generic => [qw(
      calcaire calcaires gres sable sables argile argiles argilles marne
      marnes marnocalcaire marnocalcaires marnocrayeux craie craies schiste
      schistes conglomerat conglomerats poudingue poudingues dolomie dolomies
      gypse couche couches assise assises banc bancs barre niveau niveaux
      membre groupe supergroupe sousgroupe faluns falun tuffeau tuffeaux tufs
      meuliere meulieres meliere melieres pierre pierres pierremeliere
      caillasse caillasses faisceau faisceaux terre terres lumachelle oolithe
      oolithes phtanite phtanites ampelite ampelites minerai glauconie
      calcschistes breche breches psammites tourbe travertin cendres lits
      ardoise ardoises complexe graviers galets cailloutis limons limon
      argilites molasses
    )],
    adj => [qw(
      jaune jaunes rouge rouges blanc blancs blanche blanches noir noirs
      noire noires gris grise grises vert verts verte vertes bleu bleus bleue
      bleues bigarre bigarres bigarree bigarrees grossier grossiere grossiers
      grosse grosses superieur superieure superieurs superieures inferieur
      inferieure inferieurs inferieures moyen moyenne moyens moyennes moitie
      coquillier coquilliers coquilliere lacustres marin marins argileux
      sableuse sableuses spathique spathiques lite lites construit construits
    )],
    # "à" is handled on the unfolded token (fold turns it into "a")
    func => [qw(de du des la le les au aux et sur sous)],
  },
  de => {
    generic => [qw(
      schichten schicht kalk kalke kalkstein mergel sandstein sandsteine ton
      tone tonstein schiefer tonschiefer kalkschiefer banderschiefer liaskalk
      konglomerat dolomit gips folge gruppe untergruppe obergruppe glied
      horizont banke lage quarzit kreide sande kiese kies lehm mergelkalk
      tonmergel steinmergel
    )],
    adj => [qw(
      obere oberer oberes untere unterer unteres mittlere mittlerer mittleres
      bunte buntes rote roter rotes graue grauer graues weisse weisser
      schwarze schwarzer gelbe gelber grune gruner altere alterer jungere
      jungerer
    )],
    func => [qw(der die das von vom und im am zum zur)],
  },
  es => {
    generic => [qw(
      formacion formaciones miembro grupo supergrupo subgrupo capa capas
      caliza calizas calcaries arenisca areniscas arena arenas arenal
      arenales arcilla arcillas marga margas conglomerado conglomerados
      lutita lutitas yeso yesos dolomias dolomia lignitos estratos complejo
      pizarra pizarras cuarcitas brechas tobas nivel niveles lechos mantos
      gravas limolitas banco bancos
    )],
    adj => [qw(
      rojas rojos roja rojo blancas blancos blanca negras negros grises verdes
      amarillas amarillos superiores inferiores abigarradas
    )],
    func => [qw(de del la las los el y)],
  },
  it => {
    generic => [qw(
      calcare calcari calcares calcaris arenaria arenarie argilla argille
      formazione membro gruppo strati scisti gesso gessi sabbia sabbie
      conglomerato conglomerati calcareniti marna
    )],
    adj => [qw(grigi grigie grigio rosso rossa rosse rossi bianco bianca
               bianchi azzurre azzurri varicolori inferiore superiore)],
    func => [qw(di del della delle dei degli)],
  },
);

# Known-suffix equivalence classes for StratStep2's Section 2 fast path
# (Section 11 Q13): one class per language, each just that language's `generic`
# word list above (lithology/rock-type/rank words). Not a claim that e.g.
# "Limestone" and "Sandstone" are synonyms -- it's the same "known set of
# interchangeable suffixes" the plan describes concept grouping itself as
# partly built from (Section 1: spellings "differ only by a known set of
# interchangeable suffixes, e.g. 'limestone,' 'bed,' 'coal,' 'series'"), so
# reusing this list for the fast path is consistent with how a sibling ended
# up in the same concept group in the first place -- and low-risk regardless,
# since the fast path only ever fires against an already independently-
# confirmed-Valid sibling with an identical stem (Section 2's "optional
# shortcut, not something correctness depends on"). Deliberately kept
# per-language rather than merged: an English/French pair differing by
# generic word is a translation situation (a different mechanism), not a
# same-language suffix variant.
sub suffix_classes {
  return [ grep { @$_ } map { [ @{ $LEX{$_}{generic} // [] } ] } qw(en fr de es it) ];
}

# Informal / placeholder names: unlikely to be verifiable in the literature.
my %INFORMAL = map { $_ => 1 } qw(unnamed unknown indeterminate informal undifferentiated);

# Misspelled generic terms observed in the dataset -> correct form.
# Useful as a deterministic fast path in Phase 4 (misspelling detection).
our %GENERIC_TYPO = (
  formtation => 'formation', limesetone => 'limestone',
  limstone   => 'limestone', siltsone   => 'siltstone',
);
# German compound suffixes: matched at the END of a token that is longer than
# the suffix by at least 3 letters (so "Kalk" alone is a generic hit, while
# "Muschelkalk" is a compound hit).  Deliberately excludes "ton", "sande" etc.
# which collide with English place-name endings (Bolton, Clayton ...).
my @DE_COMPOUND = qw(schichten schicht sandstein kalkstein tonstein kalk
                     mergel schiefer dolomit konglomerat quarzit folge gruppe
                     horizont gips kreide);

# German-style hyphenated rank suffix: "Hauptbuntsandstein-Formation"
my $DE_HYPHEN_RANK = qr/\p{L}-(?:formation|subformation|folge|gruppe|member|schichten|subgruppe)\b/i;

# Tie-break only (never decides English vs non-English).
my %CC_LANG = (
  (map { $_ => 'fr' } qw(FR BE LU MC)),
  (map { $_ => 'de' } qw(DE AT LI)),
  (map { $_ => 'es' } qw(ES AR MX CL CO PE VE BO EC UY PY CU)),
  (map { $_ => q(it) } qw(IT SM VA)),
);

# Build lookup hashes
my %L;   # $L{$lang}{$type}{$word} = 1
for my $lang (keys %LEX) {
  for my $type (keys %{ $LEX{$lang} }) {
    $L{$lang}{$type}{$_} = 1 for @{ $LEX{$lang}{$type} };
  }
}

# Case-fold and strip diacritics.  Also used by callers for comparisons.
sub fold {
  my ($s) = @_;
  $s = lc $s;
  $s =~ s/ß/ss/g;
  $s =~ s/œ/oe/g;
  $s =~ s/æ/ae/g;
  $s = NFD($s);
  $s =~ s/\p{Mn}//g;
  return NFC($s);
}

sub _tokens {
  my ($name) = @_;
  my @raw = grep { length } split /[\s\/,;:()\[\]"]+/, $name;
  my @out;   # each: { raw => ..., fold => ..., elision => lang? }
  for my $t (@raw) {
    # French elision at word start: d'Orbigny, l'Aube, qu'...
    if ($t =~ /^(d|l|qu|jusqu)['’](\p{L}.*)$/i) {
      push @out, { raw => "$1'", fold => fold("$1'"), elision => 'fr' };
      $t = $2;
    }
    # hyphenated compounds: keep the whole token AND its parts
    $t =~ s{\.+$}{};                    # "Ls." -> "Ls"
    next unless length $t;
    my @parts = split /-/, $t;
    push @out, { raw => $t, fold => fold(join '', @parts), whole => 1 };
    if (@parts > 1) {
      push @out, { raw => $_, fold => fold($_), part => 1 } for grep { length } @parts;
    }
  }
  return @out;
}

my @LANGS    = qw(en fr de es it);
my @NON_EN   = qw(fr de es it);
my @ROMANCE  = qw(fr es it);

sub check_language {
  my ($name, %opt) = @_;
  my $cc = uc($opt{cc} // '');
  $name = NFC($name // '');

  my %score = map { $_ => 0 } @LANGS;
  my %hits;          # $hits{$lang}{$type} = count
  my @evidence;
  my %seen;

  my $add = sub {
    my ($lang, $type, $word, $weight) = @_;
    return if $seen{"$lang:$type:$word"}++;
    $score{$lang} += $weight // $W{$type};
    $hits{$lang}{$type}++;
    push @evidence, "$lang:$type:$word";
  };

  my @toks = _tokens($name);
  my (@seq, %informal, @typos);     # @seq: whole tokens, for the word-order rule

  for my $tok (@toks) {
    my $f = $tok->{fold};
    my %info = (fold => $f, generic => 0, func => []);
    if ($tok->{elision}) {
      $add->('fr', 'func', $f);
      push @seq, { %info, func => ['fr'] };
      next;
    }
    if ($tok->{raw} =~ /^à$/i) {
      $add->('fr', 'func', 'à');
      push @seq, { %info, func => ['fr'] };
      next;
    }

    $informal{$f} = 1 if $INFORMAL{$f};
    push @typos, [$tok->{raw}, $GENERIC_TYPO{$f}] if $GENERIC_TYPO{$f};

    for my $lang (@LANGS) {
      for my $type (qw(generic adj null func)) {
        next unless $L{$lang}{$type}{$f};
        # function words only count as standalone tokens, not hyphen parts
        next if $type eq 'func' && $tok->{part};
        $add->($lang, $type, $f);
        $info{generic} = 1 if $type eq 'generic';
        push @{ $info{func} }, $lang if $type eq 'func';
      }
    }
    if ($L{shared}{generic}{$f}) {
      push @evidence, "shared:generic:$f";
      $info{generic} = 1;
    }
    # German compounds (whole tokens only, and not already a plain lexicon word)
    if (!$tok->{part} && !$L{de}{generic}{$f}) {
      for my $suf (@DE_COMPOUND) {
        if (length($f) >= length($suf) + 3 && substr($f, -length $suf) eq $suf) {
          $add->('de', 'compound', "*$suf");
          last;
        }
      }
    }
    push @seq, \%info unless $tok->{part};
  }

  $add->('de', 'compound', '-Rank') if $name =~ $DE_HYPHEN_RANK;

  # Word-order rule: a generic word immediately followed by a Romance function
  # word ("Formation de X", "Lignites du X") is Romance grammar, even when the
  # generic word itself is spelled the same in English.  English puts the
  # generic term AFTER the place name ("X Formation").
  for my $i (0 .. $#seq - 1) {
    next unless $seq[$i]{generic};
    for my $lang (grep { my $l = $_; grep { $_ eq $l } @ROMANCE } @{ $seq[$i+1]{func} }) {
      $add->($lang, 'order', "$seq[$i]{fold}+$seq[$i+1]{fold}");
    }
  }

  # Letters: weak evidence for WHICH language, never for whether non-English.
  my %charw = (
    de => [ [qr/ß/, 2], [qr/[äöüÄÖÜ]/, 0.5] ],
    es => [ [qr/[ñÑ]/, 1], [qr/[áíóúÁÍÓÚ]/, 0.5] ],
    fr => [ [qr/[çèêëîïôûùœÇÈÊËÎÏÔÛÙŒ]/, 1], [qr/[éÉ]/, 0.5] ],
  );
  for my $lang (keys %charw) {
    for my $pair (@{ $charw{$lang} }) {
      my ($re, $w) = @$pair;
      if ($name =~ $re) {
        $score{$lang} += $w;
        push @evidence, "$lang:char:" . ($name =~ /($re)/)[0];
      }
    }
  }

  # ---- Decision -----------------------------------------------------------
  my ($strong, $func) = (0, 0);
  for my $lang (@NON_EN) {
    $strong += ($hits{$lang}{$_} // 0) for qw(generic adj compound order);
    $func   += ($hits{$lang}{func} // 0);
  }
  my $en_any = ($hits{en}{generic} // 0) + ($hits{en}{adj} // 0) + ($hits{en}{null} // 0);

  # Rank words are stripped from names in the input (rank is its own column),
  # so function words with no non-English lithology/adjective evidence mean the
  # foreign words belong to the place name: "Rio de la Plata", "Sierra de la
  # Ventana".  These are NOT translated.
  my $class = $strong     ? q(NON_ENGLISH)
            : $func       ? q(ENGLISH_FOREIGN_PLACE)
            : $en_any     ? q(ENGLISH)
            :               q(SIMPLE);   # bare proper noun(s) or shared words only

  # Which non-English language?
  my ($lang, $ambiguous) = ('en', 0);
  if ($class eq 'NON_ENGLISH') {
    my @ranked = sort { $score{$b} <=> $score{$a} } @NON_EN;
    my @top = grep { $score{$_} == $score{ $ranked[0] } } @ranked;
    if (@top == 1) {
      $lang = $top[0];
    } elsif ($CC_LANG{$cc} && grep { $_ eq $CC_LANG{$cc} } @top) {
      $lang = $CC_LANG{$cc};     # country used as tie-breaker only
      push @evidence, "tiebreak:cc:$cc";
    } else {
      $lang = join '|', sort @top;
      $ambiguous = 1;
    }
  }

  return {
    name              => $name,
    class             => $class,
    needs_translation => ($class eq 'NON_ENGLISH' ? 1 : 0),
    lang              => $lang,
    ambiguous         => $ambiguous,
    informal          => (%informal ? 1 : 0),     # "Unnamed ...", "Undifferentiated ..."
    generic_typos     => \@typos,                 # [[raw, correction], ...]
    scores            => \%score,
    evidence          => \@evidence,
  };
}

# ---------------------------------------------------------------------------
# Positional modifiers (Section 3).  Returns undef, or a hashref:
#   { modifier => 'Upper', position => 'prefix'|'suffix'|'infix',
#     lang => 'en', stripped => 'Visby Beds' }
# English prefixes are always checked (English names occur in every country);
# the language-specific forms are checked for the name's detected language
# (or all of them if $lang is not given).
# ---------------------------------------------------------------------------
my %MOD = (
  en => qr/^(?<m>upper(?:most)?|middle|lower(?:most)?|basal)\s+/i,
  de => qr/^(?<m>ober(?:e[rs]?)?|mittlere[rs]?|unter(?:e[rs]?)?)\s+/i,
  fr => qr/(?<!\p{L})(?<m>sup[ée]rieure?s?|inf[ée]rieure?s?|moyenne?s?)(?!\p{L})/i,
  es => qr/(?<!\p{L})(?<m>superior(?:es)?|inferior(?:es)?|medi[oa]s?)(?!\p{L})/i,
  it => qr/(?<!\p{L})(?<m>superior[ei]|inferior[ei]|medi[oa])(?!\p{L})/i,
);

sub find_positional_modifier {
  my ($name, $lang) = @_;
  my @langs = ('en');
  if (!$lang) {
    push @langs, qw(de fr es it);
  } elsif ($lang ne 'en') {
    push @langs, grep { $MOD{$_} } split /\|/, $lang;
  }
  for my $l (@langs) {
    next unless $name =~ $MOD{$l};
    my $m = $+{m};
    my ($start, $end) = ($-[0], $+[0]);
    (my $stripped = substr($name, 0, $start) . ' ' . substr($name, $end)) =~ s/\s+/ /g;
    $stripped =~ s/^\s+|\s+$//g;
    next unless length $stripped;          # the modifier IS the name
    my $pos = $start == 0 ? 'prefix'
            : $end >= length($name) ? 'suffix' : 'infix';
    return { modifier => $m, position => $pos, lang => $l, stripped => $stripped };
  }
  return undef;
}

1;
