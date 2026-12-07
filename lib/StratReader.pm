package StratReader;
# Written by Claude, under the guidance of Michael McClennen.
# Reads the real input: pbdb.v1_strat_names_view, ordered by stratc_no (Section 4's
# "single sequential pass" assumption -- the input is pre-sorted by concept group).
# Small (~27k rows), read-only for this pipeline's purposes, so the whole thing is
# loaded into memory once, same spirit as StratIntervalDB/StratCountry. Injectable
# `rows` for tests; a real DBI connection (same STRAT_DB_* env-var convention as
# StratIntervalDB) otherwise.
# **v1_strat_names_view, not strat_names_view (2026-10-10 user decision):**
# strat_names_view is itself live/mutable (confirmed repeatedly: concept groups
# have disappeared/changed between a sample being drawn and the pipeline later
# processing it -- see CLAUDE.md's Input facts). The user created
# v1_strat_names_view as a pinned, stable snapshot that won't change even as the
# main view does, specifically so a sample/run stays reproducible. This is still
# the default here -- don't "simplify" that default back to strat_names_view --
# but every entry point below now takes an optional `view => '...'` override
# (2026-11-21, for the real main-run phase 1 against the live table: the user
# explicitly asked to use strat_names_view itself for this run, not the pinned
# snapshot, since the live table is what actually reflects strat_ms_matches'
# current Macrostrat-join state).
use strict; use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(sample_stratc_nos macrostrat_unmatched_groups);

my $VIEW = 'v1_strat_names_view';

# DBI is loaded lazily, here, rather than with a top-level `use DBI` --
# `new(rows => ...)` (offline/packaged mode, 2026-10-15) never calls this sub
# at all, so a machine with no DBI/DBD::MariaDB installed (e.g. a GPU box
# with no access to the database at all) can still run the pipeline purely
# off injected rows, without even having those modules present.
# View name is interpolated directly into SQL (a plain identifier, not a bind
# parameter -- DBI has no placeholder for a table/view name), so validate it's
# a bare identifier rather than trusting whatever a caller/CLI flag passed.
sub _view {
  my (%o) = @_;
  my $view = $o{view} // $VIEW;
  die "StratReader: invalid view name '$view'\n" unless $view =~ /^[A-Za-z_][A-Za-z0-9_]*$/;
  return $view;
}

sub _connect {
  my (%o) = @_;
  return $o{dbh} if $o{dbh};
  require DBI;
  return DBI->connect(
    $o{dsn} // sprintf('dbi:MariaDB:database=%s;host=%s;port=%s',
      $ENV{STRAT_DB_NAME} // 'pbdb', $ENV{STRAT_DB_HOST} // '127.0.0.1', $ENV{STRAT_DB_PORT} // 3306),
    $o{user} // $ENV{STRAT_DB_USER} // 'pbdbuser',
    $o{password} // $ENV{STRAT_DB_PASSWORD} // 'floop',
    { RaiseError => 1, PrintError => 0, AutoCommit => 1 });
}

# sample_stratc_nos($n, %o) -> arrayref of stratc_no, ~$n per distinct country
# (fewer if a country has fewer than $n concept groups) -- a stratified
# evaluation sample (Section 9: "spanning... a spread of countries"). Excludes
# cc='' (the one known-bad row's artifact -- stratn_no 13591 -- not a real
# country to sample against).
sub sample_stratc_nos {
  my ($n, %o) = @_;
  my $dbh  = _connect(%o);
  my $view = _view(%o);
  my $rows = $dbh->selectall_arrayref(
    "SELECT stratc_no FROM (
       SELECT cc, stratc_no, ROW_NUMBER() OVER (PARTITION BY cc ORDER BY RAND()) AS rn
       FROM (SELECT DISTINCT stratc_no, cc FROM $view WHERE cc != '') d
     ) ranked WHERE rn <= ?", undef, $n);
  return [ map { $_->[0] } @$rows ];
}

# macrostrat_unmatched_groups(%o) -> arrayref of stratc_no for concept groups
# where NOT ONE member has a row in strat_ms_matches (2026-11-21, for the real
# main run's phase 1: "check all stratigraphic names that don't match
# anything in Macrostrat"). Deliberately whole-group, not individual
# stratn_no: this pipeline's Step 2b/2c reconciliation needs every group
# member buffered together (CLAUDE.md's run_group design), and a "mixed"
# group -- one where SOME sibling already has a Macrostrat match -- is a
# different, smaller situation (confirmed live against the real data: only
# ~1,000-2,000 names depending on which view, vs ~19-20k fully-unmatched)
# deliberately deferred to a later phase rather than silently included here
# either whole (which would also sweep in the already-matched siblings,
# work phase 1 isn't meant to cover yet) or partially (which would starve
# Step 2b/2c of exactly the sibling context it needs) -- 2026-11-21 user
# decision.
sub macrostrat_unmatched_groups {
  my (%o) = @_;
  my $dbh  = _connect(%o);
  my $view = _view(%o);
  my $rows = $dbh->selectall_arrayref(
    "SELECT stratc_no FROM (
       SELECT v.stratc_no,
              SUM(m.stratn_no IS NOT NULL) AS n_matched
       FROM $view v
       LEFT JOIN strat_ms_matches m ON m.stratn_no = v.stratn_no
       GROUP BY v.stratc_no
     ) g WHERE n_matched = 0");
  return [ map { $_->[0] } @$rows ];
}

# new(rows => [ {stratn_no,stratc_no,rank,name,cc,early_age,late_age,doi}, ... ])  -- tests
# new(dbh => $dbh)  -- inject a live handle
# `doi` (2026-10-06) is strat_names_view's own record of the paper(s) cited when
# this name was entered into the database -- '' or undef for most rows, one or
# more DOIs (separator unconfirmed; StratPipeline's doi-check normalizes
# whatever it finds) otherwise. Passed through as-is, not validated/required --
# it's used only as an optional preliminary-search hint (StratPipeline), never
# a reason to skip a row the way a missing name/rank/cc is.
# new(stratc_nos => [...])  -- restrict to just these concept groups (e.g. from
#   sample_stratc_nos), for a bounded evaluation run instead of the full table
# new(stratn_nos => [...])  -- restrict to just these individual names
#   (2026-11-09, for run_pipeline.pl's --web-search-pass: the final web-search
#   rescue pass acts on individual already-finalized "Not found" names
#   scattered across many different groups, not whole concept groups, so it
#   needs this narrower filter rather than stratc_nos above). Combinable with
#   stratc_nos (ANDed) though no current caller does both at once.
# new()             -- connect via STRAT_DB_{HOST,PORT,NAME,USER,PASSWORD}, same
#   defaults as StratIntervalDB (127.0.0.1:3306/pbdb, pbdbuser/floop)
# new(view => 'strat_names_view')  -- read from a different view than the
#   default pinned v1_strat_names_view (2026-11-21, see the note above)
sub new {
  my ($class, %o) = @_;
  my $rows = $o{rows};
  unless ($rows) {
    my $dbh  = _connect(%o);
    my $view = _view(%o);
    my $sql = "SELECT stratn_no, stratc_no, rank, name, cc, early_age, late_age, doi FROM $view";
    my (@where, @bind);
    if ($o{stratc_nos} && @{ $o{stratc_nos} }) {
      push @where, 'stratc_no IN (' . join(',', ('?') x @{ $o{stratc_nos} }) . ')';
      push @bind, @{ $o{stratc_nos} };
    }
    if ($o{stratn_nos} && @{ $o{stratn_nos} }) {
      push @where, 'stratn_no IN (' . join(',', ('?') x @{ $o{stratn_nos} }) . ')';
      push @bind, @{ $o{stratn_nos} };
    }
    $sql .= ' WHERE ' . join(' AND ', @where) if @where;
    $sql .= ' ORDER BY stratc_no, stratn_no';
    $rows = $dbh->selectall_arrayref($sql, { Slice => {} }, @bind);
  }

  # One known bad row (stratn_no 13591) has a null name; skip anything missing
  # an essential field rather than letting it abort the whole run -- warn so
  # it's visible, since silently dropping input rows is exactly the kind of
  # thing that should never happen quietly.
  my @clean;
  for my $r (@$rows) {
    if (!defined $r->{name} || !length $r->{name} || !defined $r->{rank} || !length $r->{rank}
        || !defined $r->{cc} || !length $r->{cc}) {
      warn 'StratReader: skipping stratn_no=' . ($r->{stratn_no} // '?') . " (missing name/rank/cc)\n";
      next;
    }
    push @clean, $r;
  }
  return bless { rows => \@clean }, $class;
}

sub rows { return @{ $_[0]->{rows} } }

1;
