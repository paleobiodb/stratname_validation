package StratSources;
# Written by Claude, under the guidance of Michael McClennen.
# Semantic Scholar and xDD search clients. Each returns a list of normalized hit
# hashes: { source, title, text (snippets or abstract), authors, venue, year, doi, url }.
use strict; use warnings;
use HTTP::Tiny;
use StratHTTP;
use Exporter 'import';
our @EXPORT_OK = qw(s2_client xdd_client s2_search xdd_snippets);

my $S2  = 'https://api.semanticscholar.org/graph/v1/paper/search';
my $XDD = 'https://xdd.wisc.edu/api/snippets';

my $ht = HTTP::Tiny->new;
sub _qs { return $ht->www_form_urlencode({ map { ($_->[0] => $_->[1]) } @_ }) }  # HTTP::Tiny UTF-8-encodes wide strings itself

# API key is read from the environment, never hardcoded.
sub s2_client {
  my (%o) = @_;
  my %h; $h{'x-api-key'} = $ENV{S2_API_KEY} if defined $ENV{S2_API_KEY} && length $ENV{S2_API_KEY};
  return StratHTTP->new(headers => \%h, %o);
}
sub xdd_client { return StratHTTP->new(@_) }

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

1;
