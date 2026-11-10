package StratWebSearch;
# Written by Claude, under the guidance of Michael McClennen.
# A new final pass (2026-11-09 user decision): for a name that the ordinary
# pipeline already classified "Not found" (confirmed in neither Semantic
# Scholar nor xDD), try one more targeted general web search via Brave
# Search before giving up on it for good. The query template
# (`"<name> <rank>" geology of <country>`) matches what the user's own
# manual browser experiments confirmed worked well: real, on-target hits for
# three genuine Belgium stratigraphic units ("Gréseux de Florenville",
# "Hodimont formation", "Jauche member"), and correctly nothing for a
# genuine false positive ("Hendrik group", already independently confirmed
# to be a real Not Found via the StratStep2 same-unit fix).
#
# Deliberately reuses StratStep1::verify_step1/judge_hit UNCHANGED rather
# than writing a parallel judgment path: a Brave hit is just another
# normalized hit in the exact shape Semantic Scholar/xDD already produce
# (StratSources::brave_search), so the existing sufficient_context/
# about_this_unit/country-hard-filter/age-tier/rank machinery applies as-is.
# A country_match=>'other' hit still comes back as an ordinary
# country_mismatch entry in verify_step1's result, like any other source --
# but this module does nothing further with it (no Wrong Country
# escalation): the user's framing for this pass was specifically "did this
# ALSO confirm the given name in the given country," a narrower question
# than the main pipeline's, so a mismatched hit here just means "still not
# found," the same as no hit at all.
#
# rank_mode is always 'soft' here, never the main pipeline's per-name
# 'strict' (a name used at more than one rank within its concept group) --
# this pass runs over the finalized output CSV, scattered across many
# different groups, without the group-wide bookkeeping that determines
# rank_mode in the first place. Since this is a last-resort rescue for an
# already-failed name, not a repeat of the original strict-mode check, the
# softer bar (confirms the name at all, rank mismatch just becomes a
# rank_correction_candidate rather than disqualifying) is the right trade --
# a genuine Invalid-rank-grade correction still needs a corroborating
# sibling row, which StratGroupReconcile already handles separately.
use strict; use warnings;
use StratRank;
use StratSources qw(brave_search);
use StratStep1 qw(verify_step1);
use Exporter 'import';
our @EXPORT_OK = qw(web_search_query process_not_found);

# web_search_query(name => $rank_included_search_name, country_name => $cc_name)
# -> '"<name>" geology of <country>', phrase-quoting just the name/rank part
# the way the user's own manual experiments did.
sub web_search_query {
  my (%c) = @_;
  return qq("$c{name}" geology of $c{country_name});
}

# process_not_found(%ctx) -> same-shaped result as StratStep1::verify_step1:
# { status => 'valid', hit, age_tier, age_suspect, rank_stated_in_hit,
#   rank_correction_candidate, judged } | { status => 'unconfirmed', judged => [...] }
# %ctx: http (a StratSources::brave_client), name (bare, rank word NOT
# included -- this builds the search form itself, same convention as
# StratPipeline), rank_full, country_name, country_terms, bottom, top,
# ollama, tools, db, stratn_no, limit (Brave result count, default 8).
# A failed/empty search is treated as 'unconfirmed', never a die -- this
# pass is a pure bonus attempt on an already-"Not found" name, so a
# transient Brave failure should just leave that row exactly as it was,
# retriable later by simply running this pass again (run_pipeline.pl's
# --web-search-pass recomputes its own target set fresh from the output CSV
# every time, the same resumability convention --retry-errors already uses).
sub process_not_found {
  my (%a) = @_;
  my $http      = delete $a{http};
  my $limit     = delete $a{limit};
  my $stratn_no = $a{stratn_no} // '';
  my $search_name = StratRank::search_name($a{name}, $a{rank_full});
  my $query = web_search_query(name => $search_name, country_name => $a{country_name});
  print STDERR "WEBQUERY stratn_no=$stratn_no name=\"$a{name}\" query=\"$query\"\n";
  my @hits = eval { brave_search($http, $query, limit => $limit // 8) };
  if ($@) {
    warn "brave_search('$query') failed: $@";
    return { status => 'unconfirmed', judged => [] };
  }
  return { status => 'unconfirmed', judged => [] } unless @hits;
  return verify_step1(%a, name => $search_name, hits => \@hits, rank_mode => 'soft');
}

1;
