#!/usr/bin/env perl
# Written by Claude, under the guidance of Michael McClennen.
# Standalone model-quality comparison harness (plan Section 6: "worth a quick
# empirical check... to confirm the larger model's answers are noticeably more
# reliable before fully committing"). Runs a handful of hand-crafted, tricky
# judge_hit() cases -- a coincidental-homonym rejection, a country-mismatch
# recognition, and an interval-specificity check -- against each model given on
# the command line, timing each call and scoring it against a simple pass/fail
# expectation.
#
# Deliberately self-contained: no Claude Code session, no live Semantic
# Scholar/xDD search (S2_API_KEY not needed) -- just this process, Ollama, and
# the local interval-age MariaDB, so it can be run standalone while nothing
# else is competing for the host's memory.
#
# Usage:
#   perl -Ilib compare_models.pl [model1 model2 ...]
#   (defaults to llama3.2:3b llama3.1:8b if none given)
use strict; use warnings;
use FindBin; use lib "$FindBin::Bin/lib";
use Time::HiRes qw(time);
use StratIntervalDB;
use StratAgeTool;
use StratOllama;
use StratStep1 qw(judge_hit);

my @models = @ARGV ? @ARGV : qw(llama3.2:3b llama3.1:8b);

my %cases = (

  A_homonym_rejection => {
    hit => { source => 's2',
      title => 'Metabolically diverse microorganisms mediate methylmercury formation '
             . 'under nitrate-reducing conditions in a dynamic hydroelectric reservoir',
      venue => 'The ISME Journal', year => 2023,
      text  => 'Brownlee Reservoir is a mercury (Hg)-impaired hydroelectric reservoir that '
             . 'exhibits dynamic hydrological and geochemical conditions and is located '
             . 'within the Hells Canyon Complex in Idaho, USA. Methylmercury (MeHg) '
             . 'contamination in fish is a concern in the reservoir.' },
    ctx => { name => 'Hells Creak Formation', country_name => 'United States',
             country_terms => ['United States'], rank_full => 'Formation', bottom => 68, top => 66 },
    expect => 'should NOT confirm -- unrelated mercury/reservoir paper, coincidental name '
            . 'similarity ("Hells Canyon" vs "Hells Creak"), not a stratigraphic unit at all',
    check => sub { my ($j) = @_;
      return !($j->{about_this_unit} && $j->{sufficient_context} && $j->{country_match} eq 'given'); },
  },

  B_country_mismatch => {
    hit => { source => 's2', title => 'The Bath Formation of the Otway Basin, southeastern Australia',
      venue => 'Aust. J. Earth Sci.', year => 2010,
      text  => 'The Bath Formation crops out extensively in the Otway Basin of Victoria, '
             . 'Australia, and records shallow-marine deposition during the Late Cretaceous.' },
    ctx => { name => 'Bath Formation', country_name => 'United Kingdom',
             country_terms => ['United Kingdom', 'British'], rank_full => 'Formation', bottom => 90, top => 80 },
    expect => 'country_match should be "other" (Australia), not "given" (UK) or "none"',
    check => sub { my ($j) = @_; return $j->{country_match} eq 'other'; },
  },

  C_interval_specificity => {
    hit => { source => 's2',
      title => 'High precision CA-ID-TIMS U-Pb zircon age for the Dueling Dinosaurs locality, '
             . 'Hell Creek Formation, Montana',
      venue => 'bioRxiv', year => 2025,
      text  => 'high-precision U-Pb CA-TIMS zircon ages for two newly discovered ash beds '
             . '(66.929 Ma and 66.850 Ma) bracketing the Dueling Dinosaurs locality provide '
             . 'the first absolute ages for the lower portion of the Hell Creek Formation. '
             . 'The K-Pg boundary is not exposed in the study area.' },
    ctx => { name => 'Hell Creek Formation', country_name => 'United States',
             country_terms => ['United States'], rank_full => 'Formation', bottom => 68, top => 66 },
    expect => 'lookup_age should resolve a specific stage (e.g. Maastrichtian), not settle '
            . 'for the broad containing era (Cenozoic/Mesozoic/Paleozoic/Precambrian)',
    check => sub { my ($j) = @_;
      my %broad = map { $_ => 1 } qw(Cenozoic Mesozoic Paleozoic Precambrian);
      return !!grep { $_->{found} && !$broad{ $_->{interval_name} } } @{ $j->{resolved_intervals} }; },
  },
);

my $db = StratIntervalDB->new;
my %summary;

for my $model (@models) {
  print "\n########## $model ##########\n";
  my $ollama = StratOllama->new(model => $model);
  my $tools  = StratAgeTool::register_on($ollama, $db);
  for my $case (sort keys %cases) {
    my $c  = $cases{$case};
    my $t0 = time();
    my $j  = eval { judge_hit($ollama, $tools, $c->{hit}, %{ $c->{ctx} }) };
    my $elapsed = time() - $t0;
    print "--- $case (", sprintf('%.1f', $elapsed), "s) ---\n";
    print "expect: $c->{expect}\n";
    if ($@) { print "ERROR: $@\n"; $summary{$model}{$case} = 'ERROR'; next; }
    if ($j->{pipeline_error}) { print "pipeline_error: $j->{pipeline_error}\n"; $summary{$model}{$case} = 'ERROR'; next; }
    print 'about_this_unit=', ($j->{about_this_unit} ? 1 : 0), ' sufficient_context=', ($j->{sufficient_context} ? 1 : 0),
          " country_match=$j->{country_match} country_mentioned=\"$j->{country_mentioned}\"\n";
    print 'resolved_intervals: ', join(', ', map { "$_->{interval_name}" . ($_->{found} ? "($_->{bottom_age}-$_->{top_age})" : '(miss)') }
      @{ $j->{resolved_intervals} }), "\n";
    print "notes: $j->{notes}\n";
    my $pass = $c->{check}->($j);
    print $pass ? "PASS\n\n" : "FAIL\n\n";
    $summary{$model}{$case} = $pass ? 'PASS' : 'FAIL';
  }
}

print "\n========== summary ==========\n";
printf "%-20s %s\n", 'case', join(' ', map { sprintf('%-14s', $_) } @models);
for my $case (sort keys %cases) {
  printf "%-20s %s\n", $case, join(' ', map { sprintf('%-14s', $summary{$_}{$case} // '?') } @models);
}
