package StratPositionalModifier;
# Written by Claude, under the guidance of Michael McClennen.
# Positional-modifier both-forms search (plan Section 3): for a name starting
# with (or containing) "Upper"/"Middle"/"Lower" or a language equivalent, the
# prefix is usually not part of the formal name (Misspelling, stripped form is
# the correction) but occasionally is -- either because the place name itself
# is "Upper X", or because it distinguishes between separately-named units at
# the same base locality (e.g. "Lower Bodenham Bone Bed" / "Upper Bodenham
# Bone Bed", confirmed common in GB and, to a lesser extent, AU/NZ). Both
# reasons lead to the same classification (Valid, prefix and all), so this
# doesn't need to distinguish which one applies -- it just searches BOTH forms
# and goes with whichever is attested.
use strict; use warnings; use utf8;
use JSON::PP;
use StratLang;
use StratRank qw(search_name);
use StratSearch qw(hits_for_candidate);
use StratStep1 qw(verify_step1);
use Exporter 'import';
our @EXPORT_OK = qw(load_exceptions save_exceptions add_exception check_both_forms);

# --- known-exceptions list (Section 3 / 11 Q23) -----------------------------
# Starts completely empty, grows only from the pipeline's own both-forms
# checks as it runs (plus manual evaluation review) -- no seed data exists.
# A flat JSON file, loaded at startup and rewritten at each checkpoint; exact-
# name lookup only, case-insensitive.

sub load_exceptions {
  my ($path) = @_;
  return {} unless defined $path && -e $path;
  open my $fh, '<:encoding(UTF-8)', $path or die "can't read $path: $!\n";
  local $/;
  my $json = <$fh>;
  close $fh;
  return {} unless defined $json && length $json;
  my $list = JSON::PP->new->decode($json);
  return { map { lc($_) => $_ } @$list };
}

sub save_exceptions {
  my ($path, $exceptions) = @_;
  open my $fh, '>:encoding(UTF-8)', $path or die "can't write $path: $!\n";
  print $fh JSON::PP->new->canonical->pretty->encode(
    [ sort { lc($a) cmp lc($b) } values %$exceptions ]);
  close $fh;
}

sub add_exception {
  my ($exceptions, $name) = @_;
  $exceptions->{ lc $name } = $name;
  return $exceptions;
}

# --- swapped-prefix support --------------------------------------------------
# Upper/Lower (and their language equivalents) have a clear "opposite"; Middle
# and basal/uppermost-as-a-third-tier don't, so only Upper<->Lower pairs are
# swapped (plan Section 3's own worked example -- Bodenham -- is exactly this
# pair). Regex captures a language-appropriate stem; whatever grammatical
# suffix followed it in the original (German/Romance adjective endings) is
# preserved on the swapped word.
my %SWAP_STEM = (
  en => [ [qr/^lowermost$/i, 'uppermost'], [qr/^lower$/i, 'upper'],
          [qr/^uppermost$/i, 'lowermost'], [qr/^upper$/i, 'lower'] ],
  de => [ [qr/^ober/i, 'unter'], [qr/^unter/i, 'ober'] ],
  fr => [ [qr/^sup[ée]rieur/i, 'inférieur'], [qr/^inf[ée]rieur/i, 'supérieur'] ],
  es => [ [qr/^superior/i, 'inferior'], [qr/^inferior/i, 'superior'] ],
  it => [ [qr/^superior/i, 'inferior'], [qr/^inferior/i, 'superior'] ],
);

# _swap_modifier($name, $mod) -> the name with its modifier swapped to the
# opposite (Upper<->Lower et al.), or undef if this modifier has no opposite
# (Middle, basal) or its language isn't in the swap table.
sub _swap_modifier {
  my ($name, $mod) = @_;
  my $rules = $SWAP_STEM{ $mod->{lang} } or return undef;
  my $m = $mod->{modifier};
  for my $r (@$rules) {
    my ($re, $stem) = @$r;
    next unless $m =~ $re;
    my $suffix = substr($m, $+[0]);
    my $repl = $stem . $suffix;
    $repl = ucfirst($repl) if $m =~ /^\p{Upper}/;
    (my $swapped = $name) =~ s/\Q$m\E/$repl/;
    return $swapped;
  }
  return undef;
}

# $name here is always the BARE form (given, stripped, or swapped -- all
# computed from bare names elsewhere in this module); the search query and
# verify_step1's own `name` get the row's rank appended (StratRank::search_name),
# matching how the literature actually writes it -- callers keep using the bare
# form for anything that becomes an output field (the exceptions-list key, a
# Misspelling `target`).
sub _verify {
  my ($name, %ctx) = @_;
  my $search = search_name($name, $ctx{rank_full});
  my @hits = $ctx{hits_for}
    ? $ctx{hits_for}->($search)
    : hits_for_candidate($search, s2_http => $ctx{s2_http}, xdd_http => $ctx{xdd_http},
        bottom => $ctx{bottom}, top => $ctx{top}, db => $ctx{db},
        stratn_no => $ctx{stratn_no}, given_name => $ctx{name}, country_name => $ctx{country_name});
  return verify_step1(name => $search, hits => \@hits,
    map { $_ => $ctx{$_} } qw(bottom top ollama tools db country_name country_terms rank_full rank_mode stratn_no));
}

# check_both_forms(name, cc, lang, bottom, top, country_name, country_terms,
#   rank_full, rank_mode, ollama, tools, db, s2_http, xdd_http,
#   exceptions => \%exceptions (optional, from load_exceptions),
#   hits_for => sub($candidate_name) -> list of hits  # override, mainly for tests
# ->   { status => 'not_applicable' }   -- name has no positional modifier at all
#    | { status => 'valid_as_is', source => 'known_exception' }
#    | { status => 'valid_as_is', source => 'both_forms', result => $step1_result,
#        add_to_exceptions => 1 }   -- caller should add_exception+save
#    | { status => 'misspelling', target => ..., source => 'modifier_stripped'|'swapped_prefix',
#        result => $step1_result }
#    | { status => 'unresolved' }   -- neither form (nor, if applicable, the
#        swapped form) confirmed; falls through to Step 2's broader candidates
sub check_both_forms {
  my (%a) = @_;
  my $name = $a{name};
  my $mod  = StratLang::find_positional_modifier($name, $a{lang});
  return { status => 'not_applicable' } unless $mod;

  my $exceptions = $a{exceptions} // {};
  return { status => 'valid_as_is', source => 'known_exception' }
    if exists $exceptions->{ lc $name };

  my $full     = _verify($name, %a);
  my $stripped = _verify($mod->{stripped}, %a);

  my $swapped_name = _swap_modifier($name, $mod);
  my $swapped = defined $swapped_name ? _verify($swapped_name, %a) : undef;

  # Swapped-prefix check (Section 3): if the given form isn't already a good
  # confirmation on its own -- no hit confirmed it at all, or one did but only
  # as Valid-but-Age-suspect -- and the alternate modifier's hit confirms
  # *without* that same problem (clean, or no age evidence to be suspect
  # about), the swap is the better explanation and is preferred over either
  # falling through empty-handed or accepting the given form as suspect.
  # (verify_step1 doesn't distinguish "no hits at all" from "a hit existed but
  # was rejected for age" -- both count as "not already fine" here, since
  # either way the given form isn't the clean confirmation the plan's example
  # describes accepting instead of the swap.)
  my $full_ok = $full->{status} eq 'valid' && (!defined($full->{age_tier}) || $full->{age_tier} != 2);
  if (!$full_ok && $swapped && $swapped->{status} eq 'valid'
      && (!defined($swapped->{age_tier}) || $swapped->{age_tier} != 2)) {
    return { status => 'misspelling', target => $swapped_name, source => 'swapped_prefix', result => $swapped,
             full => $full, stripped => $stripped, swapped => $swapped };
  }

  if ($full->{status} eq 'valid') {
    return { status => 'valid_as_is', source => 'both_forms', result => $full, add_to_exceptions => 1,
             full => $full, stripped => $stripped, swapped => $swapped };
  }
  if ($stripped->{status} eq 'valid') {
    return { status => 'misspelling', target => $mod->{stripped}, source => 'modifier_stripped', result => $stripped,
             full => $full, stripped => $stripped, swapped => $swapped };
  }
  # Neither form (nor the swap) confirmed -- still hand back the GIVEN form's
  # own country_mismatch/rank_mismatch evidence (from $full), since a caller
  # chaining into Wrong Country / Step 2c needs exactly that, and this is the
  # only place it was gathered.
  return { status => 'unresolved', full => $full, stripped => $stripped, swapped => $swapped };
}

1;
