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
#   -1. Rock-type/adjectival-variant fast path: a CONFIRMED sibling that's
#       this name with a different or missing trailing rock-type/generic
#       word (is_rocktype_variant), or its own grammatical adjectival/
#       genitive form (is_adjectival_variant) -- instant ADDITIONAL NAME
#       (not Misspelling: the given name isn't wrong, it's a different
#       legitimate name for the same unit), no search at all (2026-10-22
#       user decision; this case was Valid with nothing to correct under a
#       narrower 2026-10-06 decision, now superseded -- see
#       is_rocktype_variant's own doc comment in the code below).
#   1. Every concept-group sibling's literal spelling, tried as a full
#      search-and-verify candidate (Section 2: "a stronger and cheaper source of
#      candidates than anything the LLM would invent").
#   2. Only if no sibling confirmed: deterministic (LLM-free) candidates --
#      StratLang's known generic-typo table and positional-modifier stripping --
#      then LLM-generated candidates (typo, diacritic, word-level, translation)
#      for whatever those two mechanical sources don't cover. Every LLM-generated
#      candidate that independently confirms via search still has to pass a
#      grounded same-unit check (judge_same_unit_hit, below) before being
#      accepted -- confirming that the candidate spelling is SOME real,
#      searchable unit doesn't prove it's the SAME unit as the original name
#      (2026-10-23 user decision; see judge_same_unit_hit's own doc comment
#      for the real false positives that motivated it).
use strict; use warnings;
use JSON::PP;
use Text::Levenshtein::Damerau qw(edistance);
use StratLang;
use StratRank qw(search_name);
use StratStep1 qw(verify_step1);
use StratSearch qw(hits_for_candidate);
use Exporter 'import';
our @EXPORT_OK = qw(is_root_plus_rocktype is_adjectival_variant
                     is_rocktype_variant deterministic_candidates generate_llm_candidates
                     judge_same_unit_hit verify_step2);

# is_root_plus_rocktype($name, $root, \@suffix_classes) -> true if $name is
# exactly $root plus one trailing generic rock-type/unit word from
# @suffix_classes (e.g. "Roblin" + "Beds" -> "Roblin Beds", or the German
# equivalent "Roblin" + "Schichten" -> "Roblin Schichten" -- suffix_classes
# already pools each language's generic/lithology words, Section 11 Q13), or
# vice versa ($root carries the word and $name is the bare stem). Originally
# a 2026-10-06 decision that this case was Valid with nothing to correct;
# **that verdict is superseded by the broader 2026-10-22 is_rocktype_variant
# check below**, which now classifies this same bare-vs-decorated
# relationship as Additional name instead (see its own doc comment) --
# `is_root_plus_rocktype` itself is kept as a tested, reusable building
# block (and is_rocktype_variant's own bare-vs-decorated case is literally
# this function), just no longer called directly for a 'valid' verdict at
# any of its three former call sites in verify_step2/StratGroupReconcile.
sub is_root_plus_rocktype {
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

# _strip_any_rocktype($str, \@suffix_classes) -> ($stem, $word): $word is the
# first trailing generic/rock-type word (from any class/language) that
# successfully strips via _strip_suffix, and $stem is what's left; if no
# such word strips, returns ($str, undef) -- $str may already BE the bare
# root, with nothing to strip at all.
sub _strip_any_rocktype {
  my ($str, $classes) = @_;
  for my $class (@$classes) {
    for my $word (@$class) {
      my $stem = _strip_suffix($str, $word);
      return ($stem, $word) if defined $stem;
    }
  }
  return ($str, undef);
}

# is_rocktype_variant($name, $other, \@suffix_classes) -> true if $name and
# $other share the same base/root once at most one trailing generic rock-
# type/lithology word is independently stripped from EACH side, and that
# reveals an actual rock-type difference between them: one side has no such
# word at all while the other does (subsuming is_root_plus_rocktype's own
# bare-vs-decorated case above), or both sides have one but it's a
# DIFFERENT word. 2026-10-22 user decision, from real Germany sample data
# (concept 9242: "Hangenberg Kalk" / sibling "Hangenberg Limestone" --
# German "Kalk" vs. its English translation "limestone", both rock-type
# words differing while the root "Hangenberg" stays the same; the SAME
# concept group's third member "Hangenberg Shale" -- a different lithology
# entirely, not even a translation -- is the same relationship too): "the
# base name is the same but the rock type is different, or the original
# name is missing a rock type and the searched name has one, or vice versa
# -- that should be an additional name." This explicitly SUPERSEDES the
# narrower 2026-10-06 root_plus_rocktype decision that the missing-vs-
# present case alone was Valid with nothing to correct -- it's still true
# that the base/root identity here is never in question (these are
# PBDB-curated concept-group siblings, independently confirmed real units),
# but the specific rock-type word IS a real, citable alternate name worth
# stating, not simply nothing to correct.
sub is_rocktype_variant {
  my ($name, $other, $classes) = @_;
  return 0 unless defined $name && defined $other && length $name && length $other;
  return 0 if lc($name) eq lc($other);
  return 0 unless $classes && @$classes;
  my ($stem_a, $word_a) = _strip_any_rocktype($name, $classes);
  my ($stem_b, $word_b) = _strip_any_rocktype($other, $classes);
  return 0 unless lc($stem_a) eq lc($stem_b);
  return 1 if defined($word_a) != defined($word_b);
  return 1 if defined($word_a) && defined($word_b) && lc($word_a) ne lc($word_b);
  return 0;
}

# is_adjectival_variant($name, $sibling_name) -> true if the two names differ
# ONLY by a trailing grammatical adjectival/genitive ending attached directly
# to the stem (unlike the whole-WORD suffix_classes list above, which needs a
# preceding space -- see `_strip_suffix`): "-an"/"-ian" (2026-09-29 user
# decision: "Aachen"/"Aachenian" -- if one is valid, the other is too) and
# "-er" (2026-10-22 user decision, from two more real Germany sample rows:
# #9084 "Göttelborner"/sibling "Göttelborn", #9873 "Honsel"/sibling
# "Honseler" -- the same German/English place-name-to-adjective pattern,
# just a different ending). This is NOT a spelling correction -- a bare place
# name and its own adjectival form are both correct, legitimate ways to refer
# to it, the same "different rendering, not an error" relationship
# "translation" candidates capture for the LLM-candidate path (see
# verify_step2 below) -- a sibling match found this way gets the
# 'additional_name' status, not 'misspelling'. Deliberately just this literal
# concatenation check (no "Italy"/"Italian"-style stem mutation, e.g. a
# dropped trailing letter) -- only what was actually asked for.
sub is_adjectival_variant {
  my ($name, $sibling_name) = @_;
  return 0 unless defined $name && defined $sibling_name && length $name && length $sibling_name;
  for my $suf (qw(ian an er)) {
    return 1 if lc($sibling_name) eq lc($name) . $suf;
    return 1 if lc($name) eq lc($sibling_name) . $suf;
  }
  return 0;
}

# Strips $suffix from the end of $str (case-insensitive, diacritic-folded --
# StratLang's suffix_classes() lexicon entries are plain ASCII, e.g.
# "banderschiefer", but the real data spells the German word with an umlaut,
# "Bänderschiefer"; caught live, 2026-10-20, in the same real Germany sample
# run as the root_plus_rocktype fixes above: "Adorf Bänderschiefer" wasn't
# recognized as root-plus-rocktype against sibling "Adorf" at all, for
# exactly this reason) if it's there as its own trailing word(s) -- not just
# a substring -- and returns the trimmed stem; undef if $suffix isn't a
# whole trailing word there.
sub _strip_suffix {
  my ($str, $suffix) = @_;
  return undef unless length($str) > length($suffix);
  my $tail = substr($str, -length($suffix));
  return undef unless StratLang::fold($tail) eq StratLang::fold($suffix);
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
          category  => { type => 'string', enum => [qw(typo diacritic word_level translation)] },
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
    "A stratigraphic unit name did not turn up in a literature search. There are "
  . "two fundamentally different reasons that can happen, and which one applies "
  . "determines the category you propose a candidate under: (1) the given name "
  . "is simply WRONG -- a typing error, a dropped/doubled/transposed letter, a "
  . "missing or wrong accent, or an entirely incorrect word -- and needs an "
  . "actual correction; or (2) the given name is NOT wrong at all, it's just a "
  . "different, equally legitimate way of referring to the exact same unit: a "
  . "different language, a different hyphenation/compounding convention for the "
  . "same German-style compound word (\"Belemniten-Schichten\" vs. "
  . "\"Belemnitenschichten\" -- same word, hyphenated or joined), an older or "
  . "alternate spelling of a place name within the name (\"Coblenz\", the old "
  . "French-derived spelling, vs. modern \"Koblenz\"), or a different "
  . "grammatical construction of the same place name (\"Coblenz Schichten\" vs. "
  . "the adjectival/genitive \"Koblenzer Schichten\"). Case (2) is a "
  . "\"translation\" candidate (the term covers all of these, not just "
  . "cross-language renderings); case (1) is \"typo\"/\"diacritic\"/\"word_level\" "
  . "as described below. Propose up to $c{max} candidates across both cases -- "
  . "most names genuinely have several plausible variants worth trying, so use "
  . "as much of that budget as you can think of real candidates for, rather "
  . "than stopping after just one. Every candidate you propose will be checked "
  . "against real literature before it's ever accepted, and an implausible "
  . "typo/diacritic/word_level guess is discarded automatically before that "
  . "even happens (see below) -- so err on the side of listing more candidates, "
  . "not fewer. Categories: "
  . "\"typo\" (a common typo -- a transposition, a dropped or doubled letter), "
  . "\"diacritic\" (a missing or wrong accent, for a non-English name), "
  . "\"word_level\" (a whole word looks wrong, e.g. a similar-sounding but "
  . "incorrect place name -- an actual ERROR, not just a different convention), "
  . "\"translation\" (case (2) above: the given name isn't wrong, it's a "
  . "DIFFERENT legitimate name/rendering/spelling for the same real unit -- "
  . "propose the one you believe the literature actually uses, e.g. given "
  . "\"Copper Shale\", propose \"Kupferschiefer\"). A \"translation\" candidate "
  . "is NOT necessarily a literal word-for-word translation into "
  . "$c{country_name}'s own language -- many units are conventionally known "
  . "throughout the literature, even in other countries' own papers, by a "
  . "name from whichever country or language first described them (so "
  . "\"Kupferschiefer\", a German name, is still the right \"translation\" "
  . "candidate for a Polish occurrence of the same unit, not a literal Polish "
  . "translation of \"Copper Shale\"). If more than one real name comes to "
  . "mind for the same unit (a literal local-language translation AND a "
  . "different, more internationally conventional name, or both a hyphenation "
  . "variant AND an archaic-spelling variant), propose more than one "
  . "\"translation\" candidate rather than picking just one guess. "
  . "Name as given: \"$c{name}\"\n"
  . "Given country: $c{country_name}\n"
  . "Given rank: " . ($c{rank_full} // '(unknown)') . "\n\n"
  . "For \"typo\"/\"diacritic\"/\"word_level\" candidates: propose anything "
  . "that's a genuinely plausible correction of an actual ERROR in THIS name's "
  . "spelling -- changed by a letter, an accent, or at most one similar-sounding "
  . "word, not a name built from unrelated words describing a DIFFERENT real "
  . "unit that merely sounds geologically plausible for the same area/age "
  . "(that's a different stratum, not a misspelling of this one) -- but don't "
  . "let that caution stop you from proposing several such guesses at once; the "
  . "plausibility check downstream, not you, is responsible for weeding out "
  . "the ones that turn out too different. A \"translation\" candidate is "
  . "exempt from that plausibility check regardless of how close or far it "
  . "looks from \"$c{name}\" -- what matters for this category is whether it's "
  . "a genuinely different, legitimate name for the SAME unit, not an edit "
  . "distance; propose one whenever such an alternate name plausibly comes to "
  . "mind, not only when you're certain. It's fine to propose none at all if "
  . "truly nothing seems plausible in any category. Respond with ONLY a JSON "
  . "object: "
  . '{"candidates":[{"spelling":...,"category":...,"rationale":...}, ...]}.';
}

# Same rationale and value as StratStep1::$MAX_JUDGMENT_ATTEMPTS (kept as a
# separate constant per module rather than a shared import, since it's a
# small, independently-tunable value, not shared state).
our $MAX_LLM_ATTEMPTS = 3;

# _plausible_misspelling($name, $candidate) -> true if $candidate is close
# enough to $name's own spelling to even be a plausible correction -- a
# length-scaled Damerau-Levenshtein distance, the same tolerance
# StratStep1's own name-presence pre-filter uses (roughly a third of the
# shorter string's length, capped at 4, 0 below 4 characters): "a name which
# is that close should count" (2026-09-29), but anything looser than that is
# a different word, not a typo. A deterministic backstop on top of the LLM
# prompt's own instructions above, not a replacement for them -- models
# aren't fully reliable at honoring "only propose a genuinely plausible
# correction" (same class of unreliability as the homonym-judgment findings
# elsewhere in this project). Caught live, 2026-10-20 (a real Germany sample
# run): the LLM's own "word_level" candidate for "Dorp" was "Bergdorf", and
# for "Feuerletten" was "Gipskeuper"/"Schilfsandstein" -- each a REAL,
# independently search-confirmable stratigraphic unit (so verify_step2
# accepted it as "the correction" once it confirmed), but none remotely
# resembles the original spelling; these are evidence of a different real
# unit, not a misspelling of this one. Checked before a candidate is even
# searched (not just before it's accepted), so an implausible LLM guess
# costs nothing beyond the one wasted generation call. Only applied to
# LLM-generated candidates -- NOT concept-group siblings (PBDB-curated as
# the same real unit regardless of how different their spellings look, by
# design) or the deterministic generic-typo/positional-modifier sources
# (already a curated, known-safe substitution, not a free-form guess). Also
# NOT applied to the LLM's own "translation" category (2026-10-22 user
# decision, see verify_step2 below): a genuine alternate name for the same
# unit can look arbitrarily close OR arbitrarily far from the original --
# cross-language renderings ("Copper Shale"/"Kupferschiefer") share no
# characters, but so do legitimate same-language variants like a
# hyphenation-convention difference ("Belemniten-Schichten"/
# "Belemnitenschichten") or an archaic place-name spelling ("Coblenz
# Schichten"/"Koblenzer Schichten", caught live 2026-10-22 reviewing #2017/
# #4886 in the Germany sample: both orthographically CLOSE enough to pass
# this gate anyway, yet still the "not actually wrong, just a different
# legitimate rendering" relationship this category exists for, not a typo).
# Edit distance says nothing about which relationship a candidate has, so
# this gate simply never applies to "translation" at all, close or far.
# Translation candidates get their own distinct 'additional_name' status
# instead of 'misspelling' -- the original name isn't wrong, it's just not
# the name/rendering the literature conventionally uses.
sub _plausible_misspelling {
  my ($name, $candidate) = @_;
  # Same words, just reordered, is always plausible regardless of raw
  # character edit distance -- a legitimate, recognized pattern for
  # Romance-language names (StratLang's own word-order rule: "generic word
  # + de/du/di + place name" vs. English's "place name + generic"), e.g.
  # "Falun de Jeurs" / "Jeurs de Falun" (real France sample data) -- not two
  # different places, just a different word order for the same name, even
  # though swapping two whole words produces a large plain edit distance.
  my @w1 = sort split ' ', lc $name;
  my @w2 = sort split ' ', lc $candidate;
  return 1 if @w1 > 1 && "@w1" eq "@w2";
  my $len = length($name) < length($candidate) ? length($name) : length($candidate);
  return 0 if $len < 4;
  my $threshold = int(($len + 2) / 3);
  $threshold = 4 if $threshold > 4;
  return edistance(lc $name, lc $candidate) <= $threshold;
}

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

my $SAME_UNIT_SCHEMA = {
  type       => 'object',
  properties => { same_unit => { type => 'boolean' }, reasoning => { type => 'string' } },
  required   => [qw(same_unit reasoning)],
};

sub _same_unit_prompt {
  my ($name, $candidate, $category, $hit, %c) = @_;
  my $excerpt = length($hit->{text} // '') ? "\nExcerpt: \"$hit->{text}\"" : '';
  return
    "The stratigraphic unit originally given as \"$name\" (given rank: " . ($c{rank_full} // 'unknown')
  . ", given country: $c{country_name}, given age: $c{bottom}-$c{top} Ma) did not itself turn up "
  . "in a literature search. A candidate rendering, \"$candidate\" (proposed as a \"$category\" "
  . "correction), DID confirm -- via this hit: \"$hit->{title}\" ($hit->{venue}, $hit->{year})."
  . "$excerpt\n\n"
  . "Decide: is \"$candidate\" genuinely the SAME real-world stratigraphic unit as \"$name\", just "
  . "under a different spelling/rendering/name -- or is it a DIFFERENT, merely similar-looking or "
  . "nearby real thing?\n\n"
  . "A genuine same-unit relationship is a NAME relationship: a direct translation into another "
  . "language, the same compound word joined vs. hyphenated, an archaic vs. modern spelling of the "
  . "identical place name, a typo/dropped-or-doubled-letter/wrong-accent correction, or the noun "
  . "vs. adjectival/genitive grammatical form of the IDENTICAL root word (e.g. \"Honsel\"/"
  . "\"Honseler\", \"Aachen\"/\"Aachenian\"). It is NOT: two different, independently-existing real "
  . "things that merely share a prefix, substring, or general theme (e.g. \"Merksem\" and "
  . "\"Merksplas\" are two separate, real Belgian towns, not grammatical forms of one root word, "
  . "even though they share \"Merks-\"); a chronostratigraphic age/stage name standing in for a "
  . "lithostratigraphic rock-unit name (e.g. \"Namurian\"/\"Tournaisian\" are time periods, not "
  . "formation names, however plausible they sound in the right place/age); or a type-locality/"
  . "nearby place name that's merely geologically associated with the same area (e.g. the city "
  . "\"Tournai\" vs. a formation called \"Burnotien\"). Being independently confirmable as some "
  . "real, plausible-sounding thing in roughly the right place/time is NOT evidence it's the SAME "
  . "unit -- a distinct real neighbor satisfies that just as well as a genuine renaming would.\n\n"
  . "The excerpt is supporting context, not a strict requirement: if it explicitly states a "
  . "synonym/alternate-name/translation relationship, that's strong confirming evidence; if it "
  . "instead lists \"$candidate\" alongside several OTHER, clearly distinct named units (as one "
  . "entry in a list, not called out as the same thing as anything else), that's a strong sign "
  . "they're separate, not the same unit. Decide primarily on whether \"$candidate\" and \"$name\" "
  . "are recognizably the SAME name under the kinds of variation described above -- using your own "
  . "specific knowledge of the languages/literature involved, not just how the excerpt happens to "
  . "be worded. State concretely in \"reasoning\" what kind of name relationship (if any) connects "
  . "them; a rationale that only argues general plausibility or geographic/thematic proximity, "
  . "without a genuine name relationship, is not a real connection and must get false.\n\n"
  . 'Respond with ONLY a JSON object: {"same_unit":true|false,"reasoning":"..."}.';
}

# Same rationale and value as StratStep1::$MAX_JUDGMENT_ATTEMPTS/
# StratWrongCountry::$MAX_LLM_ATTEMPTS (kept as a separate constant per
# module, not shared state).
my $SAME_UNIT_MAX_ATTEMPTS = 3;

# judge_same_unit_hit($ollama, $name, $candidate, $category, $hit, %c) ->
#   { same_unit => bool, reasoning => string } | { pipeline_error => ... }
# Grounded same-unit verification for an LLM-GENERATED candidate that has
# just independently confirmed via search (2026-10-23 user decision, a real
# Belgium/Netherlands sample run): confirming that SOME hit exists for the
# candidate spelling only proves the candidate names a real, searchable
# unit -- it says nothing about whether that's the SAME unit as the
# original name. Three real false positives exposed this: #3226 "Burnotien"
# (a Devonian formation) -> "Tournai" (the Tournaisian stage's type
# locality -- an age term, not this formation); #9532 "Hendrik" (a
# Netherlands Group) -> "Namurian" (a Carboniferous chronostratigraphic
# stage, not a lithostratigraphic unit at all, confirmed via an unrelated
# Spanish paper); #15118 "Merksem" -> "Merksplas" (two different, real,
# unrelated Belgian Pliocene formations that only share a "Merks-" prefix).
# All three were proposed under the "translation" category specifically
# because that's the only category exempt from `_plausible_misspelling`'s
# edit-distance gate -- the model's own generation-time `rationale` field
# (never previously inspected or verified against anything) was evidently
# not a reliable safeguard on its own. This is the same architecture as
# StratWrongCountry::judge_wrong_country_hit's `same_unit` judgment,
# grounded in the ACTUAL confirming hit rather than asking the model to
# merely restate its earlier, unverified guess -- deliberately applied to
# EVERY LLM-generated category here (typo/diacritic/word_level too, not
# just translation), since an orthographically-close candidate that passes
# the plausibility gate can still turn out to be a different, real,
# merely-similar-looking unit (the same class of risk the gate was built
# for, just the residual slice it can't catch by edit distance alone).
# Up to $SAME_UNIT_MAX_ATTEMPTS - 1 corrective retries on malformed output;
# a pipeline_error here is treated exactly like same_unit=>false by the one
# caller (verify_step2 below) -- this candidate simply isn't counted as
# confirming evidence, falling through to whatever other candidate/source
# is left, never a reason to fail the whole row (the same "a single
# candidate's own failure isn't the row's failure" spirit as
# _plausible_misspelling silently dropping an implausible guess).
sub judge_same_unit_hit {
  my ($ollama, $name, $candidate, $category, $hit, %c) = @_;
  my @msgs = ({ role => 'user', content => _same_unit_prompt($name, $candidate, $category, $hit, %c) });
  for my $attempt (1 .. $SAME_UNIT_MAX_ATTEMPTS) {
    my $resp = eval { $ollama->chat(\@msgs, undef, format => $SAME_UNIT_SCHEMA) };
    unless ($@) {
      # Plain decode, not ->utf8 -- see StratStep1::_final_judgment for why.
      my $data = eval { JSON::PP->new->decode($resp->{message}{content} // '') };
      if ($data && exists $data->{same_unit}) {
        return { same_unit => ($data->{same_unit} ? 1 : 0), reasoning => $data->{reasoning} // '' };
      }
    }
    push @msgs, { role => 'user', content =>
      'Respond again with ONLY a JSON object: {"same_unit":true|false,"reasoning":"..."}.' };
  }
  return { pipeline_error => "malformed same_unit judgment after $SAME_UNIT_MAX_ATTEMPTS attempts" };
}

# verify_step2(name, cc, bottom, top, country_name, country_terms, rank_full,
#   rank_mode, ollama, tools, db, s2_http, xdd_http,
#   siblings => [ { name => ..., confirmed => bool }, ... ],
#   suffix_classes => [ [...], ... ], max_llm_candidates => 5,
#   hits_for => sub($candidate_name) -> list of hits  # override, mainly for tests
# ) ->
#   { status => 'misspelling', target, source, hit, age_suspect,
#     rank_stated_in_hit, rank_correction_candidate, citation, all_confirmed }
#   | { status => 'additional_name', target, source, hit, age_suspect,
#     rank_stated_in_hit, rank_correction_candidate, citation, all_confirmed }
#   | { status => 'unresolved' }
# 'additional_name' (2026-10-22 user decision) is the winning candidate's own
# distinct status whenever its source is in %ADDITIONAL_NAME_SOURCE below --
# the given name isn't wrong/misspelled, it's a real, different legitimate
# name/rendering for the same unit (a different language, its own
# grammatical adjectival/genitive form, or a different/missing rock-type
# word), so it gets a different final classification (Additional name, not
# Misspelling) even though the shape of the result (a target spelling +
# citation) is identical. `citation` is captured provisionally for every
# winning candidate regardless of source (Section 2: "capture ...
# provisionally") -- whether it actually belongs in the final output is Step
# 2b's call, made once the whole concept group's status is known, not this
# step's.
#
# Sources that map to 'additional_name' rather than 'misspelling' (2026-10-22):
# the LLM's own "translation" category; a sibling match reached via
# is_adjectival_variant ('adjectival_variant'); and a sibling match reached
# via is_rocktype_variant ('rocktype_variant', which also now covers the
# bare-root-vs-root-plus-rocktype case this function itself used to return
# as a bare 'valid'/'root_plus_rocktype' before 2026-10-22 -- see that
# function's doc comment for why the verdict changed). All three are "a
# different, legitimate name/rendering for the same unit", not "this
# spelling is wrong".
my %ADDITIONAL_NAME_SOURCE = (translation => 1, adjectival_variant => 1, rocktype_variant => 1);

sub verify_step2 {
  my (%a) = @_;
  my @siblings = @{ $a{siblings} // [] };
  my %ctx = map { $_ => $a{$_} } qw(bottom top ollama tools db country_name country_terms rank_full rank_mode stratn_no);
  $ctx{hits_for} = $a{hits_for} // _default_hits_for(%a);

  # Instant "additional name" fast path for an already-CONFIRMED sibling, no
  # search at all: a rock-type-word difference (same base, a different or
  # missing rock-type/generic word -- 2026-10-22 user decision, real example
  # #9242 below) or a grammatical adjectival/genitive variant ("Honsel"/
  # "Honseler") is never a spelling error, just two legitimate names for the
  # same unit. (There used to also be a same-class suffix_classes-based
  # fast path straight to 'misspelling' here -- removed 2026-10-22: every
  # pair it could ever match is, by definition, a rock-type-word swap, so
  # is_rocktype_variant below -- strictly more general, since it doesn't
  # require both words come from the SAME per-language class -- now always
  # catches it first and correctly reclassifies it as Additional name
  # instead; keeping the old function around would have left it silently
  # unreachable dead code.) A confirmed sibling matching NEITHER check here
  # just falls through to the live sibling-search loop below, which applies
  # the identical two checks again (plus the plain Misspelling fallback) --
  # no coverage is lost, just the "no search at all" shortcut for whatever
  # relationship (if any) a real search would still need to establish.
  for my $sib (@siblings) {
    next unless $sib->{confirmed};
    if (is_rocktype_variant($a{name}, $sib->{name}, $a{suffix_classes} // [])) {
      return { status => 'additional_name', target => $sib->{name}, source => 'rocktype_variant',
               matched_sibling => $sib->{name} };
    }
    if (is_adjectival_variant($a{name}, $sib->{name})) {
      return { status => 'additional_name', target => $sib->{name}, source => 'adjectival_variant',
               matched_sibling => $sib->{name} };
    }
  }

  my @confirmed;
  for my $sib (@siblings) {
    next if lc($sib->{name}) eq lc($a{name});
    my $r = _try_candidate($sib->{name}, %ctx);
    next unless $r->{status} eq 'valid';
    # Same rocktype-variant rule as the fast path above, but reached via a
    # live search instead of the pipeline's own confirmed-so-far tracking --
    # the fast path only fires for a sibling already marked `confirmed` at
    # the time THIS row started, so a sibling reached later in the same
    # group (and only now confirmed by this very call) was falling through
    # here. Real example: #9242 "Hangenberg Kalk" confirmed against siblings
    # "Hangenberg Limestone" (translation) and "Hangenberg Shale" (different
    # lithology entirely) -- both the same rock-type-variant relationship.
    if (is_rocktype_variant($a{name}, $sib->{name}, $a{suffix_classes} // [])) {
      push @confirmed, { spelling => $sib->{name}, source => 'rocktype_variant', result => $r };
      next;
    }
    # Same adjectival-variant rule as the fast path above, but reached via a
    # live search instead of the pipeline's own confirmed-so-far tracking --
    # see that branch's comment. Real example: #9084 "Göttelborner" confirmed
    # against sibling "Göttelborn", reached here (not the fast path) because
    # "Göttelborn" wasn't YET marked confirmed when "Göttelborner" started
    # (it's processed later in the same group).
    if (is_adjectival_variant($a{name}, $sib->{name})) {
      push @confirmed, { spelling => $sib->{name}, source => 'adjectival_variant', result => $r };
      next;
    }
    push @confirmed, { spelling => $sib->{name}, source => 'sibling', result => $r };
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
      # Deterministic plausibility backstop (see _plausible_misspelling
      # above) -- NOT applied to siblings/deterministic candidates above,
      # only here, since this is the one free-form, LLM-invented source --
      # and not to "translation" candidates either (see that function's
      # doc comment: a real translation is expected to look nothing like
      # the original, so this gate would wrongly reject every one).
      next unless $c->{category} eq 'translation' || _plausible_misspelling($a{name}, $c->{spelling});
      my $r = _try_candidate($c->{spelling}, %ctx);
      next unless $r->{status} eq 'valid';
      # Grounded same-unit verification (2026-10-23 user decision) -- see
      # judge_same_unit_hit's own doc comment above for the real false
      # positives (Burnotien/Tournai, Hendrik/Namurian, Merksem/Merksplas)
      # that motivated this. A pipeline_error here or an explicit
      # same_unit=>false just drops this one candidate, same as a failed
      # plausibility check -- never a reason to fail the whole row.
      my $j = judge_same_unit_hit($a{ollama}, $a{name}, $c->{spelling}, $c->{category}, $r->{hit},
        rank_full => $a{rank_full}, country_name => $a{country_name}, bottom => $a{bottom}, top => $a{top});
      next if $j->{pipeline_error} || !$j->{same_unit};
      push @confirmed, { spelling => $c->{spelling}, source => $c->{category}, result => $r,
                          same_unit_reasoning => $j->{reasoning} };
    }
  }

  return { status => 'unresolved' } unless @confirmed;

  my $winner = @confirmed == 1 ? $confirmed[0]
             : _pick_best_candidate($a{ollama}, \@confirmed,
                 name => $a{name}, rank_full => $a{rank_full}, bottom => $a{bottom}, top => $a{top});

  return {
    status                    => ($ADDITIONAL_NAME_SOURCE{ $winner->{source} } ? 'additional_name' : 'misspelling'),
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
