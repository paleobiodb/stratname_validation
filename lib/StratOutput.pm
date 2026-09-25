package StratOutput;
# Incremental CSV output writer + resumability checkpoint (plan Section 4 /
# Section 11 Q21-22): after each concept group's Step 2b/2c reconciliation
# (StratGroupReconcile), its finalized rows are appended to the output CSV and
# its stratc_no recorded as the last-completed checkpoint -- a restart skips
# everything already written and resumes from the next unprocessed group.
use strict; use warnings;
use Text::CSV;
use Exporter 'import';
our @EXPORT_OK = qw(open_writer write_group format_reference load_checkpoint save_checkpoint);

# Output columns (Section 11 Q21: "at minimum stratn_no and name", the rest
# "TBD" -- this is that decision): stratn_no/name mirror the input's own
# identifiers so rows can be matched back; the rest cover the five-way
# classification's evidence -- correction target and rank are populated only
# when the documentation rules (Section 2b/Q6/Q16/Q19) actually call for them.
my @COLUMNS = qw(stratn_no name stratc_no classification corrected_name corrected_rank
                  age_suspect wrong_country bibliographic_reference notes);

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
      $r->{stratn_no}, $r->{name}, $stratc_no, $r->{final_classification},
      $r->{final_corrected_name} // '', $r->{final_corrected_rank} // '',
      ($r->{age_suspect} ? 1 : 0),
      ($r->{final_wrong_country} ? join(';', @{ $r->{final_wrong_country} }) : ''),
      format_reference($r->{final_bibliographic_reference}),
      $r->{note} // '',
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

1;
