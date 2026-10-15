package StratIntervalDB;
# Written by Claude, under the guidance of Michael McClennen.
# The interval-age lookup table (plan Section 11 Q3): ~1,769 rows of
# (interval_name, bottom_age, top_age) live in MariaDB as pbdb.interval_data
# (columns are actually early_age/late_age there, same bottom/top semantics as the
# input CSV's early_age/late_age -- confirmed by inspecting the live table, not
# named bottom_age/top_age as the plan prose might suggest). The table is small and
# read-only for this pipeline's purposes, so the whole thing is loaded into memory
# once and all three lookups below are pure-Perl computations over that list --
# deterministic, and trivially testable by injecting `rows` directly instead of a
# live database handle (same spirit as StratHTTP's injectable transport).
use strict; use warnings;
use Exporter 'import';
our @EXPORT_OK = ();

# interval_data also holds ~1,000 rows of magnetostratigraphic chrons and
# biostratigraphic zones (e.g. "C32r.1n", "G. cretacea PRZ") under scale_nos that
# aren't even registered in the `scales` metadata table -- fine as citable units,
# but useless as Step 1b search-retry terms (nobody titles a paper around a chron
# code) and liable to crowd out real stage names purely by having a narrow span.
# Loading from a live DB joins against `scales` and keeps only the standard
# chronostratigraphic ranks, which also incidentally drops the unregistered
# chron/zone scale_nos since they have no `scales` row to join to.
my @CHRONOSTRAT_RANKS = qw(eon/eonothem era/erathem period/system subperiod/system
                            epoch/series subepoch/series age/stage subage/stage);

# **scale_no=1 only (2026-09-29 user correction):** interval_data also holds
# regional/local correlation scales (South American SALMA land-mammal ages,
# European "MN" biozones, etc.) that pass the CHRONOSTRAT_RANKS filter above
# (they're legitimately ranked age/stage-equivalent) but are NOT the
# International Chronostratigraphic Timescale -- only scale_no=1 is. These
# regional names were showing up as WRONG interval-enrichment search terms
# (e.g. "MN 1", "Friasian", "Vorohuean", "Riochican", "Stephanian B" picked as
# the "narrowest overlapping interval" for `StratSearch`'s term ladder /
# `StratStep1b`'s retry sweep), the same "crowds out the real stage name by
# having a narrow span" failure mode as the chron/zone case above, just from a
# scale that DOES have a `scales` row to join against. Restricted at the SQL
# level so `lookup_age`/`period_of`/`overlapping_intervals` are all
# consistently ICS-only; a model's real-text `lookup_age` tool call for a
# genuinely-cited regional term (e.g. a paper that actually says "Friasian")
# will now correctly miss (`found=>0`) rather than resolve to a numeric range
# from a non-standard scale -- StratAgeTool already treats a miss as a clean,
# non-fatal result (Section 7), so this doesn't introduce a new failure mode.

# new(rows => [ {interval_name,bottom_age,top_age,scale_no}, ... ])  -- inject rows (tests,
#   and 2026-10-15 offline/packaged mode -- see below)
# new(dbh => $dbh)                                                   -- inject a live handle
# new()  -- connect via DBI using STRAT_DB_{HOST,PORT,NAME,USER,PASSWORD} env vars,
#   defaulting to this project's own dev MariaDB (host 127.0.0.1 outside Docker /
#   "mariadb" on the Docker network, port 3306, db "pbdb", user "pbdbuser", password
#   "floop" -- already checked into frontend/pbapi/config.yml, not a secret worth
#   separately protecting here, unlike the Semantic Scholar API key).
# DBI is loaded lazily, in the branch below that actually needs it, rather than
# with a top-level `use DBI` -- `new(rows => ...)` never reaches that branch,
# so a machine with no DBI/DBD::MariaDB installed at all (e.g. a GPU box with
# no access to the database) can still run the pipeline purely off injected
# rows, without needing those modules present.
sub new {
  my ($class, %o) = @_;
  my $rows = $o{rows};
  unless ($rows) {
    require DBI;
    my $dbh = $o{dbh} // DBI->connect(
      $o{dsn} // sprintf('dbi:MariaDB:database=%s;host=%s;port=%s',
        $ENV{STRAT_DB_NAME} // 'pbdb', $ENV{STRAT_DB_HOST} // '127.0.0.1', $ENV{STRAT_DB_PORT} // 3306),
      $o{user} // $ENV{STRAT_DB_USER} // 'pbdbuser',
      $o{password} // $ENV{STRAT_DB_PASSWORD} // 'floop',
      { RaiseError => 1, PrintError => 0, AutoCommit => 1 });
    my $ranks = join ',', ('?') x @CHRONOSTRAT_RANKS;
    $rows = $dbh->selectall_arrayref(
      "SELECT d.interval_name, d.early_age AS bottom_age, d.late_age AS top_age, d.scale_no
         FROM interval_data d JOIN scales s USING (scale_no)
         WHERE s.scale_rank IN ($ranks) AND d.scale_no = 1", { Slice => {} }, @CHRONOSTRAT_RANKS);
  }
  return bless { rows => $rows }, $class;
}

# lookup_age($interval_name) -> { interval_name, bottom_age, top_age } or undef.
# Case-insensitive exact match. Backs the lookup_age tool (StratAgeTool) the LLM
# calls when it recognizes an interval reference in a hit's text (Section 11 Q3).
# On the rare literal-name collision across scales (e.g. "M10n"), the lowest
# scale_no wins, for a deterministic answer.
sub lookup_age {
  my ($self, $name) = @_;
  return undef unless defined $name && length $name;
  my @m = sort { $a->{scale_no} <=> $b->{scale_no} }
          grep { lc($_->{interval_name}) eq lc($name) } @{ $self->{rows} };
  return undef unless @m;
  return { interval_name => $m[0]{interval_name},
           bottom_age    => $m[0]{bottom_age},
           top_age       => $m[0]{top_age} };
}

# period_of($age) -> name of the narrowest interval containing $age, or undef.
# Deterministic, code-side; wire as the `period_of` callback to
# StratAge::age_tier for its Precambrian "same period" tier (Section 2 / Q4).
# Ties (equal span) break on lowest scale_no, same rule as lookup_age.
sub period_of {
  my ($self, $age) = @_;
  return undef unless defined $age;
  my @m = grep { $_->{top_age} <= $age && $_->{bottom_age} >= $age } @{ $self->{rows} };
  return undef unless @m;
  @m = sort { ($a->{bottom_age} - $a->{top_age}) <=> ($b->{bottom_age} - $b->{top_age})
              || $a->{scale_no} <=> $b->{scale_no} } @m;
  return $m[0]{interval_name};
}

# overlapping_intervals($bottom, $top) -> list of interval names whose range
# overlaps the given [$top, $bottom] range (bottom = older/larger Ma, top =
# younger/smaller Ma), most specific (narrowest span) first. Deterministic,
# code-side reverse lookup for Step 1b (Section 2): no LLM involved, since the
# given age boundaries are already clean, structured numeric input.
sub overlapping_intervals {
  my ($self, $bottom, $top) = @_;
  return () unless defined $bottom && defined $top;
  my @m = grep { $_->{bottom_age} >= $top && $_->{top_age} <= $bottom } @{ $self->{rows} };
  @m = sort { ($a->{bottom_age} - $a->{top_age}) <=> ($b->{bottom_age} - $b->{top_age})
              || $a->{scale_no} <=> $b->{scale_no} } @m;
  return map { $_->{interval_name} } @m;
}

1;
