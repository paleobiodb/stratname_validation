#!/usr/bin/env perl
# Written by Claude, under the guidance of Michael McClennen.
# Run the Phase 2 language check over the input CSV.
#   perl lang_profile.pl input.csv [--out annotated.csv] [--cc FR,DE] [--min 20]
# Prints a per-country summary to STDOUT; writes a per-row annotated CSV
# (for manual review) if --out is given.
use strict;
use warnings;
use utf8;
use FindBin; use lib "$FindBin::Bin/lib";
use Getopt::Long;
use Text::CSV;
use StratLang qw(check_language find_positional_modifier);

binmode STDOUT, ':encoding(UTF-8)';

my ($out, $cc_filter, $min) = (undef, '', 1);
GetOptions('out=s' => \$out, 'cc=s' => \$cc_filter, 'min=i' => \$min)
  or die "usage: $0 input.csv [--out file.csv] [--cc FR,DE] [--min N]\n";
my $in = shift or die "usage: $0 input.csv [--out file.csv] [--cc FR,DE] [--min N]\n";
my %want = map { uc($_) => 1 } grep { length } split /,/, $cc_filter;

my $csv = Text::CSV->new({ binary => 1, auto_diag => 1 });
open my $ifh, '<:encoding(UTF-8)', $in or die "$in: $!";
my $hdr = $csv->getline($ifh);
s/^\x{FEFF}// for $hdr->[0];                        # strip BOM if present
$csv->column_names(@$hdr);

my ($ofh, $ocsv);
if ($out) {
  $ocsv = Text::CSV->new({ binary => 1, eol => "\n" });
  open $ofh, '>:encoding(UTF-8)', $out or die "$out: $!";
  $ocsv->print($ofh, [qw(stratn_no stratc_no cc rank name class needs_translation
                         lang ambiguous informal generic_typos modifier modifier_stripped evidence)]);
}

my %stat;
while (my $row = $csv->getline_hr($ifh)) {
  my $cc = uc($row->{cc} // '');
  next if %want && !$want{$cc};
  my $r = check_language($row->{name}, cc => $cc);
  my $m = find_positional_modifier($row->{name}, $r->{lang});

  my $s = $stat{$cc} //= {};
  $s->{total}++;
  $s->{ $r->{class} }++;
  if ($r->{class} eq 'NON_ENGLISH') {
    $s->{lang}{ $r->{lang} }++;
  }
  $s->{mod}++ if $m;
  $s->{informal}++ if $r->{informal};
  $s->{typo}++ if @{ $r->{generic_typos} };

  $ocsv->print($ofh, [
    @$row{qw(stratn_no stratc_no)}, $cc, $row->{rank}, $row->{name},
    @$r{qw(class needs_translation lang ambiguous informal)},
    join(" ", map { "$_->[0]>$_->[1]" } @{ $r->{generic_typos} }),
    ($m ? ($m->{modifier}, $m->{stripped}) : ('', '')),
    join(' ', @{ $r->{evidence} }),
  ]) if $ofh;
}
close $ofh if $ofh;

printf "%-4s %7s %8s %6s %7s %7s %6s %6s  %s\n",
  qw(cc total non_en pct en_fpl english simple mod), "non-English by language";
my %tot;
for my $cc (sort { $stat{$b}{total} <=> $stat{$a}{total} || $a cmp $b } keys %stat) {
  my $s = $stat{$cc};
  $tot{$_} += $s->{$_} // 0 for qw(total NON_ENGLISH ENGLISH_FOREIGN_PLACE ENGLISH SIMPLE mod);
  next if $s->{total} < $min;
  my $ne = $s->{NON_ENGLISH} // 0;
  printf "%-4s %7d %8d %5.1f%% %7d %7d %6d %6d  %s\n",
    $cc || q(??), $s->{total}, $ne, 100 * $ne / $s->{total},
    $s->{ENGLISH_FOREIGN_PLACE} // 0, $s->{ENGLISH} // 0, $s->{SIMPLE} // 0,
    $s->{mod} // 0,
    join(' ', map { "$_=$s->{lang}{$_}" } sort { $s->{lang}{$b} <=> $s->{lang}{$a} } keys %{ $s->{lang} || {} });
}
printf "%-4s %7d %8d %5.1f%% %7d %7d %6d %6d\n", q(ALL),
  @tot{qw(total NON_ENGLISH)}, 100 * $tot{NON_ENGLISH} / ($tot{total} || 1),
  @tot{qw(ENGLISH_FOREIGN_PLACE ENGLISH SIMPLE mod)};
my ($inf, $typ) = (0, 0);
$inf += $_->{informal} // 0 for values %stat;
$typ += $_->{typo}     // 0 for values %stat;
print "\ninformal/placeholder names: $inf;  names with a misspelled generic term: $typ\n";
