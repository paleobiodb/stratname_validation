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
# phrase; "fossils" plus any `extra_terms` (e.g. country name, age interval --
# StratSearch::hits_for_candidate builds this list) are added as separate,
# unquoted terms, not inside the phrase -- these are all units fossils were
# found in, so "fossils" should appear in almost every genuinely relevant
# paper's abstract, and the extra terms narrow results further (2026-09-28 user
# decision). Neither source requires every query word to be present (both rank
# on term overlap), so this only narrows/ranks results, never strictly excludes
# a hit merely for omitting one of these words. `no_fossils => 1` omits the
# standing "fossils" term entirely (2026-09-29 user decision: a last-resort
# fallback for a hit that's genuinely about the unit but whose text never
# happens to use that exact word -- StratSearch::hits_for_candidate's final
# rung).
sub s2_search {
  my ($http, $query, %o) = @_;
  my @terms = $o{no_fossils} ? () : ('fossils');
  push @terms, @{ $o{extra_terms} || [] };
  my $extra = join(' ', @terms);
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
# "fossils" plus any `extra_terms` are appended for the same reason as s2_search
# above; `no_fossils => 1` omits it the same way too.
sub xdd_snippets {
  my ($http, $term, %o) = @_;
  my @terms = $o{no_fossils} ? () : ('fossils');
  push @terms, @{ $o{extra_terms} || [] };
  my $extra = join(' ', @terms);
  my $q = length($extra) ? "$term $extra" : $term;
  my $url = "$XDD?" . _qs([term => $q], [clean => 'true'], [article_limit => $o{limit} // 10]);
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
