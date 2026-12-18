package StratSources;
# Written by Claude, under the guidance of Michael McClennen.
# Semantic Scholar, xDD, and Brave Search clients. Each returns a list of
# normalized hit hashes: { source, title, text (snippets or abstract or, for
# Brave, a search-result description), authors, venue, year, doi, url } --
# brave_search leaves authors/venue/year/doi undef, since a general web
# search result carries no bibliographic metadata.
use strict; use warnings;
use HTTP::Tiny;
use StratHTTP;
use Exporter 'import';
our @EXPORT_OK = qw(s2_client xdd_client brave_client s2_search xdd_snippets brave_search);

my $S2    = 'https://api.semanticscholar.org/graph/v1/paper/search';
my $XDD   = 'https://xdd.wisc.edu/api/snippets';
my $BRAVE = 'https://api.search.brave.com/res/v1/web/search';

# Domains that merely mirror/republish PBDB's own data, excluded from every
# brave_search query (2026-11-09 user decision, for the "Not found" final
# pass -- see StratWebSearch): a name shouldn't be able to confirm itself
# purely via its own database entry circling back through a general web
# search. paleobiodb.org and macrostrat.org are PBDB's own site and a known
# PBDB-derived export; mindat.org was added because it visibly republishes
# paleobiodb.org's own stratigraphic-unit pages (confirmed in live testing --
# a real Brave hit for "Gréseux de Florenville" was a mindat.org page
# carrying PBDB's own data verbatim).
# wikipedia.org and wikiwand.com were added 2026-12-18 (user decision) after a
# 50-name test batch: 8 of 22 confirmations rested only on one-line entries in
# Wikipedia's "List of fossiliferous stratigraphic units" pages, which are
# themselves compiled from PBDB (Fossilworks) data -- the same circularity.
my @EXCLUDED_DOMAINS = qw(paleobiodb.org macrostrat.org mindat.org wikipedia.org wikiwand.com);

my $ht = HTTP::Tiny->new;
sub _qs { return $ht->www_form_urlencode({ map { ($_->[0] => $_->[1]) } @_ }) }  # HTTP::Tiny UTF-8-encodes wide strings itself

# API key is read from the environment, never hardcoded.
sub s2_client {
  my (%o) = @_;
  my %h; $h{'x-api-key'} = $ENV{S2_API_KEY} if defined $ENV{S2_API_KEY} && length $ENV{S2_API_KEY};
  return StratHTTP->new(headers => \%h, %o);
}
sub xdd_client { return StratHTTP->new(@_) }
sub brave_client {
  my (%o) = @_;
  my %h; $h{'X-Subscription-Token'} = $ENV{BRAVE_API_KEY} if defined $ENV{BRAVE_API_KEY} && length $ENV{BRAVE_API_KEY};
  $h{'Accept'} = 'application/json';
  return StratHTTP->new(headers => \%h, %o);
}

# Phrase search of title/abstract. The name is quoted so multi-word names match as a
# phrase; any `extra_terms` (e.g. country name, age interval --
# StratSearch::hits_for_candidate builds this list) are added as separate,
# unquoted terms, not inside the phrase. Neither source requires every query
# word to be present (both rank on term overlap), so this only narrows/ranks
# results, never strictly excludes a hit merely for omitting one of these
# words. (2026-09-28: previously also added a standing "fossils" term to
# every query; removed 2026-10-06, user decision -- "does not appear to be a
# good idea.")
sub s2_search {
  my ($http, $query, %o) = @_;
  my $extra = join(' ', @{ $o{extra_terms} || [] });
  my $phrase = qq("$query");
  my $url = "$S2?" . _qs([query => length($extra) ? "$phrase $extra" : $phrase], [limit => $o{limit} // 10],
                         [fields => 'title,abstract,year,venue,externalIds,authors']);
  my $d = $http->get_json($url);
  return map {
    { source  => 's2',
      title   => $_->{title},
      text    => $_->{abstract},
      authors => join('; ', map { $_->{name} } @{ $_->{authors} || [] }),
      venue   => $_->{venue},
      year    => $_->{year},
      doi     => ($_->{externalIds} || {})->{DOI},
      url     => $_->{paperId} ? "https://www.semanticscholar.org/paper/$_->{paperId}" : undef }
  } @{ $d->{data} || [] };
}

# Full-text snippet search. `text` is the highlighted snippets joined by newlines.
# `extra_terms` are appended for the same reason as s2_search above. `doi`
# (2026-10-06, StratPipeline's doi-check preliminary step) is xDD's own
# parameter restricting results to one or more specific papers, comma-
# separated when more than one -- no equivalent exists for s2_search (Semantic
# Scholar has no "restrict to these DOIs" search parameter), so this is xDD-only.
# **`term` words are comma-separated, never space-separated (2026-10-06 user
# finding):** a real, reproducible xDD server bug -- confirmed live, outside
# Perl entirely, with plain `curl` -- combining `doi` with a MULTI-WORD `term`
# whose words are space/`+`-separated (the default application/x-www-form-
# urlencoded encoding HTTP::Tiny's own www_form_urlencode produces) makes
# xDD's server accept the connection and then never respond at all, not even
# an error. Comma-separating the words instead (percent-encoded `%2C` is
# fine -- confirmed) avoids it entirely and still returns real results, with
# or without `doi` present. So every word -- from `$term` itself and from
# every `extra_terms` entry -- is split apart and rejoined with commas here,
# rather than passing either through with its own internal spaces intact.
sub xdd_snippets {
  my ($http, $term, %o) = @_;
  my @words = split ' ', $term;
  push @words, split ' ', $_ for @{ $o{extra_terms} || [] };
  my $q = join(',', @words);
  my @qs = ([term => $q], [clean => 'true'], [article_limit => $o{limit} // 10]);
  push @qs, [doi => $o{doi}] if defined $o{doi} && length $o{doi};
  my $url = "$XDD?" . _qs(@qs);
  my $d = $http->get_json($url);
  my $data = ($d->{success} || {})->{data} || [];
  return map {
    { source  => 'xdd',
      title   => $_->{title},
      text    => join("\n", @{ $_->{highlight} || [] }),
      authors => $_->{authors},
      venue   => $_->{pubname},
      year    => (($_->{coverDate} // '') =~ /(\d{4})/ ? $1 + 0 : undef),
      doi     => $_->{doi},
      url     => $_->{URL} }
  } @$data;
}

# General web search via Brave Search (2026-11-09 user decision: a final
# pass, StratWebSearch below, for names Semantic Scholar/xDD never
# confirmed). Unlike s2_search/xdd_snippets, $query is used AS GIVEN (the
# caller builds the full phrase -- StratWebSearch::web_search_query), not
# phrase-quoted/extra_terms-assembled here, since a web search query already
# mixes a quoted name with unquoted context words in one string
# (`"Hodimont Formation" geology of Belgium`) rather than this module's own
# phrase+extra_terms convention. Every domain in @EXCLUDED_DOMAINS is
# appended as a `-site:` operator (Brave's own search syntax) so excluded
# pages are never fetched at all, AND filtered out of whatever comes back
# as defense-in-depth, in case a result still slips through under some
# other subdomain/mirror of one of them (confirmed worth doing live: a
# mindat.org hit did make it past -site:mindat.org once in testing).
# normalized hit shape matches s2_search/xdd_snippets, with authors/venue/
# year/doi left undef -- a web search result doesn't carry bibliographic
# metadata the way a literature-search API does.
sub brave_search {
  my ($http, $query, %o) = @_;
  my $excl = join(' ', map { "-site:$_" } @EXCLUDED_DOMAINS);
  my $url = "$BRAVE?" . _qs([q => "$query $excl"], [count => $o{limit} // 8]);
  my $d = $http->get_json($url);
  my @results = @{ (($d->{web} || {})->{results}) || [] };
  @results = grep {
    my $u = lc($_->{url} // '');
    !grep { $u =~ /\Q$_\E/ } @EXCLUDED_DOMAINS
  } @results;
  return map {
    { source  => 'brave',
      title   => $_->{title},
      text    => $_->{description},
      authors => undef,
      venue   => undef,
      year    => undef,
      doi     => undef,
      url     => $_->{url} }
  } @results;
}

1;
