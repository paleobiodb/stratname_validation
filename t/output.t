# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use File::Temp qw(tempfile tempdir);
use Text::CSV;
use StratOutput qw(open_writer write_group format_reference load_checkpoint save_checkpoint
                    pipeline_error_groups purge_group not_found_rows update_rows);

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
    { stratn_no => 1, name => 'Foo Formation', rank => 'Fm', country_name => 'France',
      final_classification => 'Valid', age_suspect => 0, elapsed_seconds => '12.3' },
    { stratn_no => 2, name => 'Fooo Formation', rank => 'Fm', country_name => 'France',
      final_classification => 'Misspelling',
      age_suspect => 0, elapsed_seconds => '45.6' },   # no final_corrected_name given at all here --
                                                        # write_group just writes '', regardless of why
    { stratn_no => 3, name => 'Bar Formation', rank => 'Mbr', country_name => 'Germany',
      final_classification => 'Misspelling',
      final_corrected_name => 'Baz Formation',
      final_bibliographic_reference => { title => 'The real paper', year => 2019 },
      elapsed_seconds => '78.9' },
  ]);
  close $w->{fh};

  my $csv = Text::CSV->new({ binary => 1 });
  open my $fh, '<:encoding(UTF-8)', $path or die $!;
  my $header = $csv->getline($fh);
  is_deeply($header, [qw(stratn_no name rank country_name stratc_no classification corrected_name
                          corrected_rank age_suspect wrong_country bibliographic_reference notes
                          elapsed_seconds)],
    'header written once, rank/country_name right after name');
  my $row1 = $csv->getline($fh);
  is_deeply($row1, [1, 'Foo Formation', 'Fm', 'France', 5, 'Valid', '', '', 0, '', '', '', '12.3'],
    'Valid row, including original rank/country_name');
  my $row2 = $csv->getline($fh);
  is($row2->[5], 'Misspelling'); is($row2->[6], '', 'no corrected_name given -> blank, same as any other missing field');
  is($row2->[12], '45.6', 'elapsed_seconds recorded per row');
  my $row3 = $csv->getline($fh);
  is($row3->[2], 'Mbr', 'original rank'); is($row3->[3], 'Germany', 'original country_name');
  is($row3->[6], 'Baz Formation', 'singleton misspelling: corrected_name present');
  is($row3->[10], 'The real paper; 2019', 'citation formatted');
  is($row3->[12], '78.9');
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

# --- pipeline_error_groups / purge_group ---------------------------------
{
  my $dir = tempdir(CLEANUP => 1);
  my $path = "$dir/output.csv";
  my $w = open_writer($path);
  write_group($w, 5, [
    { stratn_no => 1, name => 'Foo Formation', final_classification => 'Valid' },
    { stratn_no => 2, name => 'Bar Formation', final_classification => 'pipeline_error' },
  ]);
  write_group($w, 6, [
    { stratn_no => 3, name => 'Baz Formation', final_classification => 'Not found' },
  ]);
  write_group($w, 7, [
    { stratn_no => 4, name => 'Qux Formation', final_classification => 'pipeline_error' },
  ]);
  close $w->{fh};

  is_deeply([pipeline_error_groups($path)], [5, 7], 'finds every distinct group with a pipeline_error row');

  purge_group($path, 5);
  my $csv = Text::CSV->new({ binary => 1 });
  open my $fh, '<:encoding(UTF-8)', $path or die $!;
  my $header = $csv->getline($fh);
  my @rows; while (my $r = $csv->getline($fh)) { push @rows, $r }
  close $fh;
  is(scalar(@rows), 2, 'purge_group removes only the target group\'s rows');
  is_deeply([sort map { $_->[4] } @rows], [6, 7], 'the other groups\' rows survive untouched');
  is_deeply([pipeline_error_groups($path)], [7], 'purged group no longer shows up as an error group');
}

# --- not_found_rows / update_rows (2026-11-09, --web-search-pass) -----------
{
  my $dir = tempdir(CLEANUP => 1);
  my $path = "$dir/output.csv";
  my $w = open_writer($path);
  write_group($w, 5, [
    { stratn_no => 1, name => 'Foo Formation', final_classification => 'Valid' },
    { stratn_no => 2, name => 'Bar Formation', final_classification => 'Not found' },
  ]);
  write_group($w, 6, [
    { stratn_no => 3, name => 'Baz Formation', final_classification => 'Not found' },
    { stratn_no => 4, name => 'Qux Formation', final_classification => 'pipeline_error' },
  ]);
  close $w->{fh};

  is_deeply([not_found_rows($path)], [2, 3], 'every Not found stratn_no, sorted');

  update_rows($path, {
    2 => { classification => 'Valid', bibliographic_reference => 'A real paper; 2020', age_suspect => 1 },
  });
  my $csv = Text::CSV->new({ binary => 1 });
  open my $fh, '<:encoding(UTF-8)', $path or die $!;
  my $header = $csv->getline($fh);
  my %idx; @idx{@$header} = (0 .. $#$header);
  my @rows; while (my $r = $csv->getline($fh)) { push @rows, $r }
  close $fh;
  is(scalar(@rows), 4, 'row count unchanged -- update, not remove-and-reappend');
  my ($row2) = grep { $_->[ $idx{stratn_no} ] == 2 } @rows;
  is($row2->[ $idx{classification} ], 'Valid', 'classification updated in place');
  is($row2->[ $idx{bibliographic_reference} ], 'A real paper; 2020');
  is($row2->[ $idx{age_suspect} ], 1);
  is($row2->[ $idx{name} ], 'Bar Formation', 'untouched columns on the updated row are preserved');
  my ($row1) = grep { $_->[ $idx{stratn_no} ] == 1 } @rows;
  is($row1->[ $idx{classification} ], 'Valid', 'a row with no update at all is left byte-for-byte alone');
  is_deeply([not_found_rows($path)], [3], 'the updated row no longer counts as Not found');

  eval { update_rows($path, { 3 => { not_a_real_column => 'x' } }) };
  like($@, qr/unknown column/, 'an unknown column name dies rather than silently doing nothing');

  update_rows($path, {});   # no-op, must not touch the file
  is(scalar(@{[not_found_rows($path)]}), 1, 'an empty update set is a true no-op');
}

done_testing;
