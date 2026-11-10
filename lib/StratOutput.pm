package StratOutput;
# Written by Claude, under the guidance of Michael McClennen.
# Incremental CSV output writer + resumability checkpoint (plan Section 4 /
# Section 11 Q21-22): after each concept group's Step 2b/2c reconciliation
# (StratGroupReconcile), its finalized rows are appended to the output CSV and
# its stratc_no recorded as the last-completed checkpoint -- a restart skips
# everything already written and resumes from the next unprocessed group.
use strict; use warnings;
use Text::CSV;
use Exporter 'import';
our @EXPORT_OK = qw(open_writer write_group format_reference load_checkpoint save_checkpoint
                     pipeline_error_groups purge_group not_found_rows update_rows);

# Output columns (Section 11 Q21: "at minimum stratn_no and name", the rest
# "TBD" -- this is that decision): stratn_no/name mirror the input's own
# identifiers so rows can be matched back; the rest cover the five-way
# classification's evidence -- correction target and rank are populated only
# when the documentation rules (Section 2b/Q6/Q16/Q19) actually call for them.
# `rank`/`country_name` (2026-10-06 user decision, "to make debugging
# easier") are this row's ORIGINAL given rank code (e.g. "Fm") and resolved
# country name (e.g. "Czechia") -- not a correction/decision, just the input
# context, placed right after `name` so a reviewer can see what was actually
# given without cross-referencing the input DB. elapsed_seconds is
# StratPipeline::run_group's own per-name timing (wall-clock seconds for that
# one process_name call) -- not part of the plan's schema, added for
# operational visibility into where the pipeline's time actually goes.
my @COLUMNS = qw(stratn_no name rank country_name stratc_no classification corrected_name
                  corrected_rank age_suspect wrong_country bibliographic_reference notes
                  elapsed_seconds);

# open_writer($path) -> { fh, csv }, appending. Writes the header only for a
# genuinely fresh (missing or empty) file, so a resumed run doesn't duplicate it.
sub open_writer {
  my ($path) = @_;
  my $is_new = !-e $path || -z $path;
  open my $fh, '>>:encoding(UTF-8)', $path or die "can't open $path: $!\n";
  my $csv = Text::CSV->new({ binary => 1, eol => "\n" }) or die Text::CSV->error_diag;
  $csv->print($fh, \@COLUMNS) if $is_new;
  return { fh => $fh, csv => $csv };
}

# format_reference($hit) -> a single human-readable citation string (title;
# authors; venue; year; doi; url -- whichever fields are present), or '' for
# no hit. One flat string keeps the CSV a plain flat table.
sub format_reference {
  my ($hit) = @_;
  return '' unless $hit;
  my @parts = grep { length($_ // '') }
              map { $hit->{$_} } qw(title authors venue year doi url);
  return join('; ', @parts);
}

# write_group($writer, $stratc_no, \@finalized) -- appends one group's rows
# (already run through StratGroupReconcile::reconcile_group) and flushes, so
# output is genuinely durable at each checkpoint, not just buffered in memory.
sub write_group {
  my ($writer, $stratc_no, $finalized) = @_;
  for my $r (@$finalized) {
    $writer->{csv}->print($writer->{fh}, [
      $r->{stratn_no}, $r->{name}, $r->{rank} // '', $r->{country_name} // '',
      $stratc_no, $r->{final_classification},
      $r->{final_corrected_name} // '', $r->{final_corrected_rank} // '',
      ($r->{age_suspect} ? 1 : 0),
      ($r->{final_wrong_country} ? join(';', @{ $r->{final_wrong_country} }) : ''),
      format_reference($r->{final_bibliographic_reference}),
      $r->{note} // '',
      $r->{elapsed_seconds} // '',
    ]);
  }
  $writer->{fh}->flush;
}

# load_checkpoint($path) -> the last-completed stratc_no, or undef if there's
# no checkpoint yet (a fresh run).
sub load_checkpoint {
  my ($path) = @_;
  return undef unless -e $path;
  open my $fh, '<', $path or die "can't read $path: $!\n";
  my $v = <$fh>;
  close $fh;
  return undef unless defined $v;
  chomp $v;
  return length($v) ? $v + 0 : undef;
}

sub save_checkpoint {
  my ($path, $stratc_no) = @_;
  open my $fh, '>', $path or die "can't write $path: $!\n";
  print $fh "$stratc_no\n";
  close $fh;
}

# pipeline_error_groups($path) -> sorted list of distinct stratc_no that have
# at least one classification=pipeline_error row in an existing output CSV
# (run_pipeline.pl's --retry-errors: Section 7's "never a silent real
# classification" failures, worth automatically reprocessing).
sub pipeline_error_groups {
  my ($path) = @_;
  my $csv = Text::CSV->new({ binary => 1 });
  open my $fh, '<:encoding(UTF-8)', $path or die "can't read $path: $!\n";
  my $header = $csv->getline($fh);
  $csv->column_names(@$header);
  my %groups;
  while (my $row = $csv->getline_hr($fh)) {
    $groups{ $row->{stratc_no} } = 1 if ($row->{classification} // '') eq 'pipeline_error';
  }
  close $fh;
  return sort { $a <=> $b } keys %groups;
}

# purge_group($path, $stratc_no) -- rewrites $path with every row for
# $stratc_no removed (header and all other rows kept), so a caller can then
# append that group's freshly reprocessed rows without duplicating it.
sub purge_group {
  my ($path, $stratc_no) = @_;
  my $csv = Text::CSV->new({ binary => 1, eol => "\n" });
  open my $fh, '<:encoding(UTF-8)', $path or die "can't read $path: $!\n";
  my $header = $csv->getline($fh);
  my ($idx) = grep { $header->[$_] eq 'stratc_no' } 0 .. $#$header;
  my @keep = ($header);
  while (my $row = $csv->getline($fh)) {
    push @keep, $row unless $row->[$idx] eq $stratc_no;
  }
  close $fh;
  open my $ofh, '>:encoding(UTF-8)', $path or die "can't write $path: $!\n";
  $csv->print($ofh, $_) for @keep;
  close $ofh;
}

# not_found_rows($path) -> sorted list of distinct stratn_no with
# classification='Not found' in an existing output CSV -- the target set for
# run_pipeline.pl's --web-search-pass (2026-11-09 user decision): a final
# pass trying one more search (Brave, via StratWebSearch) for exactly the
# names that confirmed in neither Semantic Scholar nor xDD.
sub not_found_rows {
  my ($path) = @_;
  my $csv = Text::CSV->new({ binary => 1 });
  open my $fh, '<:encoding(UTF-8)', $path or die "can't read $path: $!\n";
  my $header = $csv->getline($fh);
  $csv->column_names(@$header);
  my @stratns;
  while (my $row = $csv->getline_hr($fh)) {
    push @stratns, $row->{stratn_no} if ($row->{classification} // '') eq 'Not found';
  }
  close $fh;
  return sort { $a <=> $b } @stratns;
}

# update_rows($path, \%updates) -- rewrites $path with each row whose
# stratn_no is a key of %updates having those columns overwritten in place;
# header, row order, and every other row/column are left untouched. Shape:
# { $stratn_no => { classification => ..., bibliographic_reference => ..., ... } }
# -- only the columns actually present in the inner hashref are changed.
# Built for --web-search-pass (2026-11-09): unlike purge_group (whole-group
# remove-then-reappend, for the retry modes' "reprocess the whole group
# together" design), this updates individual already-finalized names in
# place, scattered across many different groups, with no group
# reconciliation to redo.
sub update_rows {
  my ($path, $updates) = @_;
  return unless %$updates;
  my $csv = Text::CSV->new({ binary => 1, eol => "\n" });
  open my $fh, '<:encoding(UTF-8)', $path or die "can't read $path: $!\n";
  my $header = $csv->getline($fh);
  my %col_idx; @col_idx{@$header} = (0 .. $#$header);
  my @rows = ($header);
  while (my $row = $csv->getline($fh)) {
    my $u = $updates->{ $row->[ $col_idx{stratn_no} ] };
    if ($u) {
      for my $col (keys %$u) {
        die "update_rows: unknown column '$col'\n" unless exists $col_idx{$col};
        $row->[ $col_idx{$col} ] = $u->{$col};
      }
    }
    push @rows, $row;
  }
  close $fh;
  open my $ofh, '>:encoding(UTF-8)', $path or die "can't write $path: $!\n";
  $csv->print($ofh, $_) for @rows;
  close $ofh;
}

1;
