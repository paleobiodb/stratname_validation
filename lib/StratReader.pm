package StratReader;
# Reads the real input: pbdb.strat_names_view, ordered by stratc_no (Section 4's
# "single sequential pass" assumption -- the input is pre-sorted by concept group).
# Small (~27k rows), read-only for this pipeline's purposes, so the whole thing is
# loaded into memory once, same spirit as StratIntervalDB/StratCountry. Injectable
# `rows` for tests; a real DBI connection (same STRAT_DB_* env-var convention as
# StratIntervalDB) otherwise.
use strict; use warnings;
use DBI;
use Exporter 'import';
our @EXPORT_OK = ();

# new(rows => [ {stratn_no,stratc_no,rank,name,cc,early_age,late_age}, ... ])  -- tests
# new(dbh => $dbh)  -- inject a live handle
# new()             -- connect via STRAT_DB_{HOST,PORT,NAME,USER,PASSWORD}, same
#   defaults as StratIntervalDB (127.0.0.1:3306/pbdb, pbdbuser/floop)
sub new {
  my ($class, %o) = @_;
  my $rows = $o{rows};
  unless ($rows) {
    my $dbh = $o{dbh} // DBI->connect(
      $o{dsn} // sprintf('dbi:MariaDB:database=%s;host=%s;port=%s',
        $ENV{STRAT_DB_NAME} // 'pbdb', $ENV{STRAT_DB_HOST} // '127.0.0.1', $ENV{STRAT_DB_PORT} // 3306),
      $o{user} // $ENV{STRAT_DB_USER} // 'pbdbuser',
      $o{password} // $ENV{STRAT_DB_PASSWORD} // 'floop',
      { RaiseError => 1, PrintError => 0, AutoCommit => 1 });
    $rows = $dbh->selectall_arrayref(
      'SELECT stratn_no, stratc_no, rank, name, cc, early_age, late_age
         FROM strat_names_view ORDER BY stratc_no, stratn_no', { Slice => {} });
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
