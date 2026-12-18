package StratGeolex;
# Written by Claude, under the guidance of Michael McClennen.
# A final pass over "Not found" names (2026-12-18 user decision), like
# StratWebSearch but against the Geolex.org multi-country stratigraphic
# database (the Geologic TimeScale Foundation / Deep Time Digital Earth's
# umbrella over chinalex, indplex, vietlex, kazakhstanlex, etc.) -- one of
# the "official national stratigraphic name websites" the user wants
# searched. One GET to general.php searches every sub-site at once and
# returns, per region/province/period, links to per-unit detail pages.
#
# Only a result whose own name matches the name being looked up is followed
# up (exact match after folding case/diacritics and dropping rank words --
# Geolex.org's own search is a substring match, so "Majiagou" also returns
# anything merely containing it), and at most $MAX_DETAIL detail pages are
# fetched per name. The detail page's opening text (period, age interval,
# province, type locality and naming) becomes the hit's `text`, with the
# region/province prepended so StratStep1::judge_hit's own country check has
# something to compare against, and the result goes through
# StratStep1::verify_step1 UNCHANGED, the same architecture as
# StratWebSearch -- no parallel judgment path.
#
# The "Macrostrat" region Geolex.org mixes into its results is skipped: this
# project's phase 1 is, by construction, names Macrostrat didn't match, and a
# name shouldn't confirm itself through a mirror of another database (the
# same reasoning as StratSources' excluded Brave domains).
use strict; use warnings;
use Unicode::Normalize qw(NFD);
use Encode qw(decode encode_utf8);
use StratRank;
use StratStep1 qw(verify_step1);
use Exporter 'import';
our @EXPORT_OK = qw(geolex_search_url parse_results fold_name geolex_hits process_geolex);

my $BASE = 'https://geolex.org/general.php';
my $MAX_DETAIL = 3;
my $SNIPPET_CHARS = 1500;
my %RANK_WORD = map { $_ => 1 }
  qw(fm formation gp group mbr member suite beds bed sgp supergroup subgroup);

sub geolex_search_url {
  my ($name) = @_;
  my $q = encode_utf8($name); $q =~ s/([^A-Za-z0-9\-._~ ])/sprintf('%%%02X', ord($1))/ge; $q =~ s/ /%20/g;
  return "$BASE?search=$q&searchtype=Period&filterperiod=All&agefilterstart=&agefilterend="
       . "&lithoSearch=&fossilSearch=&filterregion%5B%5D=All";
}

# fold_name($s) -> lowercase, diacritic-free, punctuation-to-space, rank words dropped.
sub fold_name {
  my ($s) = @_;
  $s = NFD($s // ''); $s =~ s/\p{NonspacingMark}//g;
  $s = lc $s; $s =~ s/[^\p{L}\p{N}]+/ /g;
  return join ' ', grep { length && !$RANK_WORD{$_} } split / /, $s;
}

# parse_results($html) -> list of { region, province, period, name, url },
# in page order, Macrostrat skipped, duplicates (same region+url) dropped.
sub parse_results {
  my ($html) = @_;
  my (@out, %seen);
  my ($region, $province, $period) = ('', '', '');
  while ($html =~ m{
      <h3\s+class="region-title">\s*([^<]*?)\s*</h3>
    | <h4\s+class="province-title">\s*([^<]*?)\s*</h4>
    | <h5\s+class="period-title">\s*([^<]*?)\s*</h5>
    | <div\s+class="formation-item"[^>]*>\s*<a\s+href="([^"]+)"[^>]*>\s*([^<]*?)\s*</a>
  }gx) {
    if    (defined $1) { ($region, $province, $period) = ($1, '', '') }
    elsif (defined $2) { ($province, $period) = ($2, '') }
    elsif (defined $3) { $period = $3 }
    else {
      next if lc($region) eq 'macrostrat';
      my ($url, $name) = ($4, $5);
      $url =~ s/&amp;/&/g; $url =~ s/ /%20/g;   # hrefs carry raw spaces
      next if $seen{"$region\0$url"}++;
      push @out, { region => $region, province => $province, period => $period,
                   name => $name, url => $url };
    }
  }
  return @out;
}

sub _clean_text {
  my ($html) = @_;
  $html =~ s{<script.*?</script>}{ }gs; $html =~ s{<style.*?</style>}{ }gs;
  $html =~ s/<[^>]*>/ /g; $html =~ s/&nbsp;/ /g; $html =~ s/&amp;/&/g;
  $html =~ s/&#x27;|&#039;|&apos;/'/g; $html =~ s/&quot;/"/g;
  $html =~ s/\s+/ /g; $html =~ s/^ | $//g;
  return $html;
}

sub _as_chars {
  my ($bytes) = @_;
  my $s = eval { decode('UTF-8', $bytes, Encode::FB_CROAK) };
  return defined $s ? $s : decode('ISO-8859-1', $bytes);
}

# geolex_hits($http, $name) -> normalized hits (same shape as the other
# sources), one per matching unit detail page. $http is a StratHTTP.
sub geolex_hits {
  my ($http, $name, %o) = @_;
  my $want = fold_name($name);
  return () unless length $want;
  my @found = grep { fold_name($_->{name}) eq $want }
              parse_results(_as_chars($http->get_text(geolex_search_url($name))));
  my (@hits, %url_done);
  for my $f (@found) {
    next if $url_done{ $f->{url} }++;
    last if keys(%url_done) > ($o{max_detail} // $MAX_DETAIL);
    my $text = _clean_text(_as_chars($http->get_text($f->{url})));
    my $i = index($text, $f->{name});
    $text = substr($text, $i) if $i > 0;
    $text = substr($text, 0, $SNIPPET_CHARS);
    my $where = join(', ', grep { length } $f->{region}, $f->{province});
    push @hits, {
      source  => 'geolex', title => "$f->{name} (Geolex.org: $where)",
      text    => "Region: $f->{region}. Province: $f->{province}. Period: $f->{period}. $text",
      authors => undef, venue => 'Geolex.org', year => undef, doi => undef, url => $f->{url},
    };
  }
  return @hits;
}

# process_geolex(%ctx) -> same-shaped result as StratStep1::verify_step1 /
# StratWebSearch::process_not_found. A failed search is 'unconfirmed', never
# a die (a pure bonus attempt on an already-"Not found" name; the row just
# stays as it was, retriable by running the pass again).
sub process_geolex {
  my (%a) = @_;
  my $http = delete $a{http};
  my $stratn_no = $a{stratn_no} // '';
  my $search_name = StratRank::search_name($a{name}, $a{rank_full});
  print STDERR "GEOLEXQUERY stratn_no=$stratn_no name=\"$a{name}\"\n";
  my @hits = eval { geolex_hits($http, $a{name}) };
  if ($@) {
    warn "geolex_hits('$a{name}') failed: $@";
    return { status => 'unconfirmed', judged => [] };
  }
  return { status => 'unconfirmed', judged => [] } unless @hits;
  return verify_step1(%a, name => $search_name, hits => \@hits, rank_mode => 'soft');
}

1;
