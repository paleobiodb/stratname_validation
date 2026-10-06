package StratStep2;
# Written by Claude, under the guidance of Michael McClennen.
# Step 2: misspelling candidate generation (plan Section 2), run when Steps 1/1b
# found nothing for a name. Generates plausible correction candidates and checks
# each one via the same search-and-judge machinery as Step 1 (including Step 1b's
# interval-enriched retry), reusing the FAILING name's own given country/rank/age
# context throughout -- a candidate spelling only matters if it's attested for the
# same real-world unit, not just attested somewhere.
#
# Candidate sources, cheapest/most-trusted first:
#   -1. Root-plus-rock-type check: a CONFIRMED sibling that's this name with
#       (or without) one trailing generic rock-type/unit word -- instant
#       VALID (not Misspelling: there's nothing to correct), no search at
#       all (2026-10-06 user decision).
#   0. Suffix fast path: a CONFIRMED sibling differing by exactly one known
#      suffix -- instant Misspelling, no search at all (Section 2/11 Q13).
#   1. Every concept-group sibling's literal spelling, tried as a full
#      search-and-verify candidate (Section 2: "a stronger and cheaper source of
#      candidates than anything the LLM would invent").
#   2. Only if no sibling confirmed: deterministic (LLM-free) candidates --
#      StratLang's known generic-typo table and positional-modifier stripping --
#      then LLM-generated candidates (typo, diacritic, word-level) for whatever
#      those two mechanical sources don't cover.
use strict; use warnings;
use JSON::PP;
use StratLang;
use StratRank qw(search_name);
use StratStep1 qw(verify_step1);
use StratSearch qw(hits_for_candidate);
use Exporter 'import';
our @EXPORT_OK = qw(suffix_fastpath_misspelling deterministic_candidates
                     generate_llm_candidates verify_step2);

# suffix_fastpath_misspelling($name, $sibling_name, \@suffix_classes) -> the
# sibling's spelling if $name and $sibling_name differ by exactly one suffix
# drawn from the same equivalence class in @suffix_classes (each class an
# arrayref of interchangeable trailing words/phrases, e.g.
# ['Limestone','Formation','Fm']), OR by the adjectival "-an"/"-ian" ending
# checked by `_adjectival_suffix_match` below (unconditional, independent of
# @suffix_classes), else undef. The suffix_classes list is optional and likely
# incomplete (Section 2 / 11 Q13) -- it's purely a fast-path shortcut; a pair
# whose suffixes aren't listed together simply falls through to the full
# sibling search-and-verify path, which doesn't depend on this list at all, so
# an incomplete list only costs speed on the margin, never correctness.
sub suffix_fastpath_misspelling {
  my ($name, $sibling_name, $classes) = @_;
  return undef unless defined $name && defined $sibling_name;
  return $sibling_name if _adjectival_suffix_match($name, $sibling_name);
  return undef unless $classes && @$classes;
  for my $class (@$classes) {
    for my $suf1 (@$class) {
      my $stem1 = _strip_suffix($name, $suf1);
      next unless defined $stem1;
      for my $suf2 (@$class) {
        next if lc($suf1) eq lc($suf2);
        my $stem2 = _strip_suffix($sibling_name, $suf2);
        next unless defined $stem2 && lc($stem1) eq lc($stem2);
        return $sibling_name;
      }
    }
  }
  return undef;
}

# _is_root_plus_rocktype($name, $root, \@suffix_classes) -> true if $name is
# exactly $root plus one trailing generic rock-type/unit word from
# @suffix_classes (e.g. "Roblin" + "Beds" -> "Roblin Beds", or the German
# equivalent "Roblin" + "Schichten" -> "Roblin Schichten" -- suffix_classes
# already pools each language's generic/lithology words, Section 11 Q13), or
# vice versa ($root carries the word and $name is the bare stem). 2026-10-06
# user decision, from a real example (concept 16685: "Roblin" confirmed
# Valid via real search, siblings "Roblin Beds" and "Roblin Schichten" (its
# German translation) were landing as Misspelling via the full
# sibling-search path): "if the root name is valid, then any name composed
# of the root plus rock-type words is also valid" -- this is NOT a
# correction (there's no "wrong" spelling to fix), just the same name
# optionally decorated with a descriptor word, so it's Valid, not
# Misspelling. Deliberately only ONE trailing word (no recursive multi-word
# stacking, e.g. "Foo Clay Formation") -- not asked for.
sub _is_root_plus_rocktype {
  my ($name, $root, $classes) = @_;
  return 0 unless defined $name && defined $root && $classes && @$classes;
  for my $class (@$classes) {
    for my $word (@$class) {
      my $stem = _strip_suffix($name, $word);
      return 1 if defined $stem && lc($stem) eq lc($root);
      my $stem2 = _strip_suffix($root, $word);
      return 1 if defined $stem2 && lc($stem2) eq lc($name);
    }
  }
  return 0;
}

# Adjectival "-an"/"-ian" suffix variant check (2026-09-29 user decision):
# "Aachen"/"Aachenian" -- a name differing from a sibling ONLY by a trailing
# "-an" or "-ian" grammatical ending, attached directly to the stem (unlike
# the whole-WORD suffix_classes list above, which needs a preceding space --
# see `_strip_suffix`) -- is the same underlying unit under two spellings; if
# one is confirmed, the other is too, rather than being spent on a real search
# candidate by candidate. Deliberately just this literal concatenation check
# (no "Italy"/"Italian"-style stem mutation, e.g. a dropped trailing letter)
# -- only what was actually asked for.
sub _adjectival_suffix_match {
  my ($name, $sibling_name) = @_;
  return 0 unless defined $name && defined $sibling_name && length $name && length $sibling_name;
  for my $suf (qw(ian an)) {
    return 1 if lc($sibling_name) eq lc($name) . $suf;
    return 1 if lc($name) eq lc($sibling_name) . $suf;
  }
  return 0;
}

# Strips $suffix from the end of $str (case-insensitive) if it's there as its
# own trailing word(s) -- not just a substring -- and returns the trimmed stem;
# undef if $suffix isn't a whole trailing word there.
sub _strip_suffix {
  my ($str, $suffix) = @_;
  return undef unless length($str) > length($suffix);
  my $tail = substr($str, -length($suffix));
  return undef unless lc($tail) eq lc($suffix);
  my $stem = substr($str, 0, length($str) - length($suffix));
  return undef unless $stem =~ /\s$/;
  $stem =~ s/\s+$//;
  return $stem;
}

# deterministic_candidates($name, $cc) -> list of { spelling, category }.
# The two free, LLM-free correction sources: StratLang's known generic-typo
# table (CLAUDE.md: "a Phase 4 fast path") and the positional-modifier-stripped
# form (StratLang::find_positional_modifier) -- tried before asking the LLM to
# invent anything, since both are deterministic and already-established.
sub deterministic_candidates {
  my ($name, $cc) = @_;
  my @out;
  my $lc = StratLang::check_language($name, cc => $cc);
  for my $pair (@{ $lc->{generic_typos} }) {
    my ($raw, $fix) = @$pair;
    my $cased = ($raw =~ /^\p{Upper}/) ? ucfirst($fix) : $fix;
    (my $fixed = $name) =~ s/\Q$raw\E/$cased/;
    push @out, { spelling => $fixed, category => 'generic_typo' } if $fixed ne $name;
  }
  my $mod = StratLang::find_positional_modifier($name, $lc->{lang});
  push @out, { spelling => $mod->{stripped}, category => 'positional_modifier' } if $mod;
  return @out;
}

my $CANDIDATES_SCHEMA = {
  type       => 'object',
  properties => {
    candidates => {
      type  => 'array',
      items => {
        type       => 'object',
        properties => {
          spelling  => { type => 'string' },
          category  => { type => 'string', enum => [qw(typo diacritic word_level)] },
          rationale => { type => 'string' },
        },
        required => [qw(spelling category rationale)],
      },
    },
  },
  required => ['candidates'],
};

sub _candidate_gen_prompt {
  my (%c) = @_;
  return
    "A stratigraphic unit name did not turn up in a literature search and may be "
  . "misspelled. Propose up to $c{max} plausible correction candidates, each "
  . "falling into one of these categories: "
  . "\"typo\" (a common typo -- a transposition, a dropped or doubled letter), "
  . "\"diacritic\" (a missing or wrong accent, for a non-English name), "
  . "\"word_level\" (a whole word looks wrong, e.g. a similar-sounding but "
  . "incorrect place name). "
  . "Name as given: \"$c{name}\"\n"
  . "Given country: $c{country_name}\n"
  . "Given rank: " . ($c{rank_full} // '(unknown)') . "\n\n"
  . "Only propose candidates that are genuinely plausible corrections of THIS "
  . "name -- not unrelated guesses. It's fine to propose none if nothing seems "
  . "plausible. Respond with ONLY a JSON object: "
  . '{"candidates":[{"spelling":...,"category":...,"rationale":...}, ...]}.';
}

# Same rationale and value as StratStep1::$MAX_JUDGMENT_ATTEMPTS (kept as a
# separate constant per module rather than a shared import, since it's a
# small, independently-tunable value, not shared state).
our $MAX_LLM_ATTEMPTS = 3;

# generate_llm_candidates($ollama, name=>, country_name=>, rank_full=>,
#   max_candidates => 5) -> list of { spelling, category, rationale }.
# Up to $MAX_LLM_ATTEMPTS - 1 corrective retries on malformed output (Section
# 7; raised from 1 to 2, 2026-09-29 -- see StratStep1 for why); if it's still
# malformed after every attempt, returns an empty list rather than dying -- a
# name with no LLM candidates just falls through to "unresolved", same as if
# the model had genuinely found nothing plausible to propose.
sub generate_llm_candidates {
  my ($ollama, %c) = @_;
  my $max = $c{max_candidates} // 5;
  my @msgs = ({ role => 'user', content => _candidate_gen_prompt(%c, max => $max) });
  for my $attempt (1 .. $MAX_LLM_ATTEMPTS) {
    my $resp = eval { $ollama->chat(\@msgs, undef, format => $CANDIDATES_SCHEMA) };
    unless ($@) {
      # Plain decode, not ->utf8 -- see StratStep1::_final_judgment for why
      # (the content here is already a decoded Perl string, not raw bytes).
      my $data = eval { JSON::PP->new->decode($resp->{message}{content} // '') };
      if ($data && ref $data->{candidates} eq 'ARRAY') {
        my @out = grep { defined $_->{spelling} && length $_->{spelling}
                          && lc($_->{spelling}) ne lc($c{name}) } @{ $data->{candidates} };
        splice(@out, $max) if @out > $max;
        return @out;
      }
    }
    push @msgs, { role => 'user', content =>
      'Respond again with ONLY a JSON object: '
    . '{"candidates":[{"spelling":...,"category":...,"rationale":...}, ...]}.' };
  }
  return ();
}

my $PICK_SCHEMA = {
  type       => 'object',
  properties => { chosen_spelling => { type => 'string' }, reasoning => { type => 'string' } },
  required   => [qw(chosen_spelling reasoning)],
};

sub _pick_prompt {
  my ($confirmed, %c) = @_;
  my $list = join "\n", map { my $r = $_->{result};
    "- \"$_->{spelling}\" (source: $_->{source}"
  . (defined $r->{age_tier} ? ", age tier $r->{age_tier}" . ($r->{age_suspect} ? ' suspect' : '') : ", no age evidence")
  . (length($r->{rank_stated_in_hit} // '') ? ", stated rank: $r->{rank_stated_in_hit}" : '')
  . "): from \"$r->{hit}{title}\" ($r->{hit}{venue}, $r->{hit}{year})"
  } @$confirmed;
  return
    "The stratigraphic unit originally given as \"$c{name}\" (given rank: "
  . ($c{rank_full} // '(unknown)') . ", given age: $c{bottom}-$c{top} Ma) did not "
  . "itself turn up in literature search, but more than one CORRECTED spelling did. "
  . "Which one is the more likely intended correction, given the rank/age context "
  . "and the original name's likely intent? Two similar-looking confirmed spellings "
  . "can still be unrelated homonym units from different places or times -- prefer "
  . "the one whose evidence actually fits.\n\nCandidates:\n$list\n\n"
  . 'Respond with ONLY a JSON object: {"chosen_spelling":"...","reasoning":"..."} '
  . 'where chosen_spelling is exactly one of the candidate spellings listed above.';
}

sub _tier_rank { my $t = shift; return !defined($t) ? 1 : $t == 1 ? 0 : 2 }

# Deterministic fallback if the LLM tie-break call never produces a usable
# answer (Section 7: correctness shouldn't hinge on the model formatting a
# response correctly). Prefers a clean (tier 1) age match over a suspect (tier
# 2) one, with no-age-evidence in between, then prefers a sibling-sourced
# candidate (Section 2: siblings are the stronger, cheaper evidence) over one
# the LLM invented.
sub _fallback_best {
  my ($confirmed) = @_;
  my @sorted = sort {
       _tier_rank($a->{result}{age_tier}) <=> _tier_rank($b->{result}{age_tier})
    || ($a->{source} eq 'sibling' ? 0 : 1) <=> ($b->{source} eq 'sibling' ? 0 : 1)
  } @$confirmed;
  return $sorted[0];
}

sub _pick_best_candidate {
  my ($ollama, $confirmed, %c) = @_;
  return $confirmed->[0] unless $ollama;
  my @msgs = ({ role => 'user', content => _pick_prompt($confirmed, %c) });
  for my $attempt (1 .. $MAX_LLM_ATTEMPTS) {
    my $resp = eval { $ollama->chat(\@msgs, undef, format => $PICK_SCHEMA) };
    unless ($@) {
      # Plain decode, not ->utf8 -- see StratStep1::_final_judgment for why.
      my $data = eval { JSON::PP->new->decode($resp->{message}{content} // '') };
      if ($data && defined $data->{chosen_spelling}) {
        my ($match) = grep { $_->{spelling} eq $data->{chosen_spelling} } @$confirmed;
        return $match if $match;
      }
    }
    push @msgs, { role => 'user', content =>
      'Respond again with ONLY a JSON object: {"chosen_spelling":"...","reasoning":"..."} '
    . 'where chosen_spelling is EXACTLY one of the candidate spellings given above, '
    . 'copied verbatim.' };
  }
  return _fallback_best($confirmed);
}

# Default hits_for: StratSearch's fetch+Step-1b-retry combo -- exactly "checked
# the same way as Step 1... including the Step 1b interval-enriched retry for
# each candidate" (Section 2).
sub _default_hits_for {
  my (%a) = @_;
  return sub { hits_for_candidate($_[0], s2_http => $a{s2_http}, xdd_http => $a{xdd_http},
                                   bottom => $a{bottom}, top => $a{top}, db => $a{db},
                                   stratn_no => $a{stratn_no}, given_name => $a{name},
                                   country_name => $a{country_name}) };
}

# $cand is the BARE candidate spelling (matching the dataset's own rank-
# stripped convention, per CLAUDE.md's "Input facts"); the actual search query
# and verify_step1's own `name` (used in the judge_hit prompt) get the row's
# rank appended, since that's how the literature actually writes it -- but
# $cand itself, not this rank-appended form, is what callers store as the
# candidate's `spelling`/`target`.
sub _try_candidate {
  my ($cand, %ctx) = @_;
  my $search = search_name($cand, $ctx{rank_full});
  my @hits = $ctx{hits_for}->($search);
  return verify_step1(
    name => $search, bottom => $ctx{bottom}, top => $ctx{top}, hits => \@hits,
    ollama => $ctx{ollama}, tools => $ctx{tools}, db => $ctx{db},
    country_name => $ctx{country_name}, country_terms => $ctx{country_terms},
    rank_full => $ctx{rank_full}, rank_mode => $ctx{rank_mode}, stratn_no => $ctx{stratn_no},
  );
}

# verify_step2(name, cc, bottom, top, country_name, country_terms, rank_full,
#   rank_mode, ollama, tools, db, s2_http, xdd_http,
#   siblings => [ { name => ..., confirmed => bool }, ... ],
#   suffix_classes => [ [...], ... ], max_llm_candidates => 5,
#   hits_for => sub($candidate_name) -> list of hits  # override, mainly for tests
# ) ->
#   { status => 'valid', source => 'root_plus_rocktype', matched_sibling }
#   | { status => 'misspelling', target, source, hit, age_suspect,
#     rank_stated_in_hit, rank_correction_candidate, citation, all_confirmed }
#   | { status => 'unresolved' }
# `citation` is captured provisionally for every winning candidate regardless of
# source (Section 2: "capture ... provisionally") -- whether it actually belongs
# in the final output is Step 2b's call, made once the whole concept group's
# status is known, not this step's.
sub verify_step2 {
  my (%a) = @_;
  my @siblings = @{ $a{siblings} // [] };
  my %ctx = map { $_ => $a{$_} } qw(bottom top ollama tools db country_name country_terms rank_full rank_mode stratn_no);
  $ctx{hits_for} = $a{hits_for} // _default_hits_for(%a);

  for my $sib (@siblings) {
    next unless $sib->{confirmed};
    if (_is_root_plus_rocktype($a{name}, $sib->{name}, $a{suffix_classes} // [])) {
      return { status => 'valid', source => 'root_plus_rocktype', matched_sibling => $sib->{name} };
    }
    my $target = suffix_fastpath_misspelling($a{name}, $sib->{name}, $a{suffix_classes} // []);
    return { status => 'misspelling', target => $target, source => 'suffix_fastpath',
             matched_sibling => $sib->{name} } if defined $target;
  }

  my @confirmed;
  for my $sib (@siblings) {
    next if lc($sib->{name}) eq lc($a{name});
    my $r = _try_candidate($sib->{name}, %ctx);
    push @confirmed, { spelling => $sib->{name}, source => 'sibling', result => $r }
      if $r->{status} eq 'valid';
  }

  my %seen = (lc($a{name}) => 1);
  if (!@confirmed) {
    # Cheapest, most-trusted-after-siblings first: the two deterministic (LLM-free)
    # sources. Only if those also come up empty do we pay for an LLM candidate-
    # generation call at all.
    for my $c (deterministic_candidates($a{name}, $a{cc})) {
      next if $seen{ lc $c->{spelling} }++;
      my $r = _try_candidate($c->{spelling}, %ctx);
      push @confirmed, { spelling => $c->{spelling}, source => $c->{category}, result => $r }
        if $r->{status} eq 'valid';
    }
  }
  if (!@confirmed && $a{ollama}) {
    my @llm = generate_llm_candidates($a{ollama}, name => $a{name}, country_name => $a{country_name},
      rank_full => $a{rank_full}, max_candidates => $a{max_llm_candidates} // 5);
    for my $c (@llm) {
      next if $seen{ lc $c->{spelling} }++;
      my $r = _try_candidate($c->{spelling}, %ctx);
      push @confirmed, { spelling => $c->{spelling}, source => $c->{category}, result => $r }
        if $r->{status} eq 'valid';
    }
  }

  return { status => 'unresolved' } unless @confirmed;

  my $winner = @confirmed == 1 ? $confirmed[0]
             : _pick_best_candidate($a{ollama}, \@confirmed,
                 name => $a{name}, rank_full => $a{rank_full}, bottom => $a{bottom}, top => $a{top});

  return {
    status                    => 'misspelling',
    target                    => $winner->{spelling},
    source                    => $winner->{source},
    hit                       => $winner->{result}{hit},
    age_suspect               => $winner->{result}{age_suspect},
    rank_stated_in_hit        => $winner->{result}{rank_stated_in_hit},
    rank_correction_candidate => $winner->{result}{rank_correction_candidate},
    citation                  => $winner->{result}{hit},
    all_confirmed             => \@confirmed,
  };
}

1;
