#!/usr/bin/env perl
# Runs the full stratigraphic name verification pipeline (plan Section 4:
# "single sequential pass") against the real input, pbdb.strat_names_view,
# ordered by stratc_no. Resumable: writes output incrementally per concept
# group and checkpoints the last-completed stratc_no, so a restart skips
# everything already done.
#
#   perl run_pipeline.pl [--out output.csv] [--checkpoint checkpoint.txt]
#                         [--exceptions exceptions.json] [--model MODEL]
#                         [--limit N] [--progress-every N]
#
# Needs Ollama reachable (default model llama3.1:8b) and S2_API_KEY set for
# real Semantic Scholar search (xDD needs no key). See CLAUDE.md for the
# performance finding: this is a genuinely long-running job on CPU-only
# hardware -- --limit is there for a bounded trial run, not the real thing.
use strict;
use warnings;
use utf8;
use FindBin; use lib "$FindBin::Bin/lib";
use Getopt::Long;
use StratReader;
use StratIntervalDB;
use StratOllama;
use StratAgeTool;
use StratSources qw(s2_client xdd_client);
use StratPipeline qw(run_group);
use StratGroupReconcile qw(reconcile_group);
use StratOutput qw(open_writer write_group load_checkpoint save_checkpoint);
use StratPositionalModifier qw(load_exceptions save_exceptions);
use StratLang qw(suffix_classes);

binmode STDOUT, ':encoding(UTF-8)';
binmode STDERR, ':encoding(UTF-8)';

my $out             = 'strat_output.csv';
my $checkpoint_path = 'strat_checkpoint.txt';
my $exceptions_path = 'strat_exceptions.json';
my $model           = 'llama3.1:8b';
my $limit;              # stop after this many groups (bounded trial runs)
my $progress_every  = 1;

GetOptions(
  'out=s'             => \$out,
  'checkpoint=s'      => \$checkpoint_path,
  'exceptions=s'      => \$exceptions_path,
  'model=s'           => \$model,
  'limit=i'           => \$limit,
  'progress-every=i'  => \$progress_every,
) or die "usage: $0 [--out file.csv] [--checkpoint file] [--exceptions file] "
       . "[--model NAME] [--limit N] [--progress-every N]\n";

my $reader = StratReader->new;
my $db     = StratIntervalDB->new;
my $ollama = StratOllama->new(model => $model);
my $tools  = StratAgeTool::register_on($ollama, $db);
my $s2     = s2_client(min_interval => 1);
my $xdd    = xdd_client(min_interval => 1);

my $checkpoint = load_checkpoint($checkpoint_path);
my $exceptions = load_exceptions($exceptions_path);
my $writer      = open_writer($out);

print STDERR "Resuming after stratc_no=$checkpoint\n" if defined $checkpoint;

my %shared = (
  ollama => $ollama, tools => $tools, db => $db, s2_http => $s2, xdd_http => $xdd,
  exceptions => $exceptions, suffix_classes => suffix_classes(),   # Section 11 Q13, from StratLang's %LEX
);

my @rows = $reader->rows;
my ($i, $n_groups, $n_names) = (0, 0, 0);
while ($i < @rows) {
  my $stratc_no = $rows[$i]{stratc_no};
  my @group;
  while ($i < @rows && $rows[$i]{stratc_no} == $stratc_no) { push @group, $rows[$i]; $i++ }

  if (defined $checkpoint && $stratc_no <= $checkpoint) {
    next;   # already done in a prior run
  }

  my $raw = run_group(\@group, %shared);
  my $finalized = reconcile_group($raw);
  write_group($writer, $stratc_no, $finalized);
  save_checkpoint($checkpoint_path, $stratc_no);
  save_exceptions($exceptions_path, $exceptions);

  $n_groups++; $n_names += @group;
  if ($n_groups % $progress_every == 0) {
    print STDERR "stratc_no=$stratc_no  groups=$n_groups  names=$n_names\n";
  }
  last if defined $limit && $n_groups >= $limit;
}

close $writer->{fh};
print STDERR "Done. $n_groups groups / $n_names names processed this run. Output: $out\n";
