use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use File::Temp qw(tempfile tempdir);
use Text::CSV;
use StratOutput qw(open_writer write_group format_reference load_checkpoint save_checkpoint);

# --- format_reference ---------------------------------------------------------
is(format_reference(undef), '', 'no hit -> empty string');
is(format_reference({ title => 'T', authors => 'A', venue => 'V', year => 2020, doi => '10.1/x', url => 'http://x' }),
  'T; A; V; 2020; 10.1/x; http://x', 'all fields joined');
is(format_reference({ title => 'T' }), 'T', 'missing fields simply omitted');
is(format_reference({}), '', 'no populated fields -> empty string');

# --- checkpoint -----------------------------------------------------------
{
  my $dir = tempdir(CLEANUP => 1);
  my $path = "$dir/checkpoint.txt";
  is(load_checkpoint($path), undef, 'no checkpoint file yet -> undef');
  save_checkpoint($path, 42);
  is(load_checkpoint($path), 42, 'round-trips');
  save_checkpoint($path, 100);
  is(load_checkpoint($path), 100, 'overwrites, not appends');
}

# --- open_writer / write_group ------------------------------------------------
{
  my $dir = tempdir(CLEANUP => 1);
  my $path = "$dir/output.csv";

  my $w = open_writer($path);
  write_group($w, 5, [
    { stratn_no => 1, name => 'Foo Formation', final_classification => 'Valid', age_suspect => 0 },
    { stratn_no => 2, name => 'Fooo Formation', final_classification => 'Misspelling',
      age_suspect => 0 },   # bare flag: sibling covers it, no corrected_name
    { stratn_no => 3, name => 'Bar Formation', final_classification => 'Misspelling',
      final_corrected_name => 'Baz Formation',
      final_bibliographic_reference => { title => 'The real paper', year => 2019 } },
  ]);
  close $w->{fh};

  my $csv = Text::CSV->new({ binary => 1 });
  open my $fh, '<:encoding(UTF-8)', $path or die $!;
  my $header = $csv->getline($fh);
  is_deeply($header, [qw(stratn_no name stratc_no classification corrected_name corrected_rank
                          age_suspect wrong_country bibliographic_reference notes)], 'header written once');
  my $row1 = $csv->getline($fh);
  is_deeply($row1, [1, 'Foo Formation', 5, 'Valid', '', '', 0, '', '', ''], 'Valid row');
  my $row2 = $csv->getline($fh);
  is($row2->[3], 'Misspelling'); is($row2->[4], '', 'bare flag: no corrected_name');
  my $row3 = $csv->getline($fh);
  is($row3->[4], 'Baz Formation', 'singleton misspelling: corrected_name present');
  is($row3->[8], 'The real paper; 2019', 'citation formatted');
  ok(!$csv->getline($fh), 'exactly three data rows');
  close $fh;

  # resuming: opening again on the same (non-empty) file must NOT rewrite the header
  my $w2 = open_writer($path);
  write_group($w2, 6, [{ stratn_no => 4, name => 'Another', final_classification => 'Not found' }]);
  close $w2->{fh};
  open $fh, '<:encoding(UTF-8)', $path or die $!;
  my @lines = <$fh>;
  close $fh;
  is(scalar(grep { /^stratn_no,/ } @lines), 1, 'header appears exactly once across two writer opens');
  is(scalar @lines, 5, '1 header + 4 data rows total');
}

done_testing;
