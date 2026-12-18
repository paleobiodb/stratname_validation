#!/usr/bin/env perl
# Written by Claude, under the guidance of Michael McClennen.
# Runs the full stratigraphic name verification pipeline (plan Section 4:
# "single sequential pass") against the real input, pbdb.v1_strat_names_view
# (a pinned, stable snapshot the user maintains separately from the live,
# mutable strat_names_view -- see StratReader.pm and CLAUDE.md, 2026-10-10),
# ordered by stratc_no. Resumable: writes output incrementally per concept
# group and checkpoints the last-completed stratc_no, so a restart skips
# everything already done.
#
#   perl run_pipeline.pl [--out output.csv] [--checkpoint checkpoint.txt]
#                         [--exceptions exceptions.json] [--model MODEL]
#                         [--limit N] [--progress-every N]
#                         [--sample-per-country N] [--sample-file file.json]
#                         [--macrostrat-unmatched] [--view NAME]
#                         [--llm-backend ollama|claude] [--api-url URL]
#                         [--thinking]
#                         [--s2-interval SECONDS]
#                         [--price-input $/MTok] [--price-output $/MTok]
#                         [--retry-errors]
#
# --retry-errors reprocesses every concept group that has a `pipeline_error`
# row in the EXISTING --out file (a name-level failure -- e.g. a search
# provider outage that exhausted StratHTTP's retries -- Section 7: never a
# silent real classification), instead of reading from stratc_no order or a
# sample file. Re-processes the WHOLE group, not just the failed row: a
# group's Step 2b/2c reconciliation needs every member's status together, so
# a sibling that already succeeded is worth a little redundant re-work to
# keep that consistent. Re-computes the error set FRESH from --out's current
# contents every time it's invoked (a group's stale rows are purged from
# --out only once its own fresh replacement is written), so it needs no
# separate checkpoint -- interrupt it and just run --retry-errors again;
# whatever's still marked pipeline_error is what's left to do. --checkpoint
# is unused in this mode. Exits early with a message if --out has no
# pipeline_error rows.
#
# --retry-range MIN:MAX reprocesses every group from the EXISTING --sample-file
# whose stratc_no falls in [MIN,MAX] -- for redoing a stretch that was
# silently mis-processed rather than cleanly flagged pipeline_error (caught
# live 2026-09-28: fetch_hits used to swallow a fully-failed search, S2/xDD
# both down, as a legitimate zero-hit result -- see StratStep1.pm -- so a
# sustained S2 429 outage produced ordinary-looking "Not found" rows instead
# of pipeline_error for stratc_no 6984-16939). Uses the same purge-then-append
# mechanics as --retry-errors (no checkpoint, safely re-runnable). Mutually
# exclusive with --retry-errors.
#
# --sample-per-country N draws a stratified evaluation sample (Section 9:
# "spanning... a spread of countries") instead of the full table: ~N concept
# groups per distinct country (fewer if a country has fewer than N). The
# sampled stratc_no list is saved to --sample-file on first use and reloaded
# from there on any later run with the same --sample-file, so a resumed run
# (via --checkpoint) sees the identical group set rather than a fresh random
# draw -- resumability depends on this.
#
# --macrostrat-unmatched (2026-11-21 user decision, the real main run's
# phase 1) selects every concept group where NOT ONE member has a row in
# strat_ms_matches (a join against Macrostrat's own name matches) -- i.e.
# "check all stratigraphic names that don't match anything in Macrostrat"
# first, deferring groups with at least one already-Macrostrat-matched
# sibling ("mixed" groups -- a much smaller set) to a later phase, so every
# group this phase touches keeps full sibling context for Step 2b/2c
# reconciliation. Same --sample-file save/reload resumability mechanism as
# --sample-per-country above (and compatible with --retry-range, which
# already sources its group list from --sample-file). Mutually exclusive
# with --sample-per-country.
#
# --view NAME overrides StratReader's default pinned snapshot
# (v1_strat_names_view) with a different view/table to read from -- e.g.
# --view strat_names_view to read the live, mutable view directly (2026-11-21
# user request, for this same phase-1 main run: strat_ms_matches reflects the
# live table's current state, so the live view is what phase 1 is checked
# against this time, not the reproducibility-pinned snapshot used for sample
# runs elsewhere in this project). Applies to every StratReader query this
# script makes (the main row read, --sample-per-country/--macrostrat-unmatched's
# own group-finding queries, and --web-search-pass's stratn_nos lookup).
#
# --llm-backend claude uses the real Claude API (StratClaude) instead of local
# Ollama -- built to get a measured cost estimate for the full run and to
# sidestep the local CPU/memory ceiling (CLAUDE.md's Performance finding).
# Needs ANTHROPIC_API_KEY set. --model then defaults to claude-sonnet-5
# instead of llama3.1:8b (pass --model explicitly to use a different one).
# At exit, prints accumulated token usage and an estimated cost (a built-in
# price table covers claude-sonnet-5/haiku-4-5/opus-5; --price-input/
# --price-output overrides or covers any other model).
#
# --s2-interval SECONDS sets the minimum pacing between Semantic Scholar requests
# (default 2; raise it, e.g. 4, if a run hits many HTTP 429 rate-limit failures).
#
# --llm-backend ollama (default) needs Ollama reachable (default model
# llama3.1:8b). Either backend needs S2_API_KEY set for real Semantic Scholar
# search (xDD needs no key). See CLAUDE.md for the performance finding: the
# Ollama backend is a genuinely long-running job on CPU-only hardware --
# --limit is there for a bounded trial run, not the real thing.
#
# --api-url URL overrides the backend's own default endpoint
# (StratOllama's http://localhost:11434 or StratClaude's
# https://api.anthropic.com) -- e.g. a remote/non-default Ollama host, or an
# Anthropic-API-compatible proxy. Passed straight through as `base_url` to
# whichever backend's constructor; unset by default, so existing behavior is
# unchanged unless this is given.
#
# --thinking / --no-thinking (claude backend only; 2026-11-20, from the new
# CHTC-provided qwen3.8-27b endpoint -- see CLAUDE.md). This model thinks
# by default, which sends reasoning_effort=none with every request when
# disabled, turning off that model's thinking/reasoning token generation.
# **Thinking is now OFF BY DEFAULT (2026-11-21 user decision)**: a real
# 50-group/73-name A/B sample run (CLAUDE.md) found no-thinking ~3.7x faster
# and ~35% fewer total tokens with no observed quality regression, so that's
# now the standing default for this backend. --thinking opts back into the
# old thinking-on behavior; --no-thinking is kept as a no-op synonym for the
# (now default) off state, so existing commands/scripts still work unchanged.
# Passed straight through to StratClaude as `no_thinking => 1` (or 0 for
# --thinking); silently has no effect on the ollama backend, which has no
# such knob. Whenever thinking ends up off (the default, or explicit
# --no-thinking), max_tool_rounds is also raised to 20 (from StratOllama/
# StratClaude's shared default of 6) -- live testing found the model leans on
# more sequential lookup_age calls to double-check itself without its usual
# extended reasoning, and hit the default round cap at least once.
# --thinking restores the shared default of 6 rounds along with thinking itself.
#
# --web-search-pass (2026-11-09 user decision) is a final pass, separate from
# the main run/--retry-* modes above: for every name already classified
# "Not found" in the EXISTING --out file (confirmed in neither Semantic
# Scholar nor xDD), try one more targeted general web search via Brave
# Search (StratWebSearch/StratSources::brave_search; needs BRAVE_API_KEY)
# before giving up on it for good. Updates just those rows' classification
# (to "Valid", with a citation) in place when a hit confirms the name --
# everything else in --out, including row order and every other row, is
# left untouched. Needs BRAVE_API_KEY set and --out to already exist.
# Mutually exclusive with --retry-errors/--retry-range (this pass has its
# own, simpler "recompute the target set fresh from --out every time"
# resumability, the same spirit as --retry-errors). Honors --rows-file for
# the original row data (bottom/top ages, country, rank) the same way the
# main run does, since --out alone doesn't carry that.
#
# --geolex-pass is the same pass run against Geolex.org (StratGeolex; no API
# key needed) instead of Brave: one GET searches every country sub-site at
# once, and a unit whose name matches is judged from its detail page. Same
# update-in-place and resumability behavior; --web-search-names caps it too.
#
# --web-search-limit N is how many Brave results to fetch per query (default 8;
# Brave itself rejects more than 20). --web-search-names N caps how many
# Not-found names one run tries (the first N in the file, so a small test
# batch can be run before committing to the full set; later runs pick up
# whichever rows are still Not found).
use strict;
use warnings;
use utf8;
use FindBin; use lib "$FindBin::Bin/lib";
use Getopt::Long;
use JSON::PP;
use StratReader qw(sample_stratc_nos macrostrat_unmatched_groups);
use StratIntervalDB;
use StratOllama;
use StratClaude;
use StratAgeTool;
use StratRank;
use StratCountry;
use StratSources qw(s2_client xdd_client brave_client);
use StratPipeline qw(run_group);
use StratGroupReconcile qw(reconcile_group);
use StratWebSearch qw(process_not_found);
use StratGeolex qw(process_geolex);
use StratOutput qw(open_writer write_group format_reference load_checkpoint save_checkpoint
                    pipeline_error_groups purge_group not_found_rows update_rows);
use StratPositionalModifier qw(load_exceptions save_exceptions);
use StratLang qw(suffix_classes);

binmode STDOUT, ':encoding(UTF-8)';
binmode STDERR, ':encoding(UTF-8)';
# Autoflush STDERR: progress lines must land on disk as each group finishes,
# not sit in a buffer -- otherwise a hard kill (e.g. an out-of-memory
# termination, as happened on 2026-09-25) loses the whole log even though the
# checkpoint/output CSV (which flush explicitly per group) survive intact.
STDERR->autoflush(1);

my $out             = 'strat_output.csv';
my $checkpoint_path = 'strat_checkpoint.txt';
my $exceptions_path = 'strat_exceptions.json';
my $model           = 'llama3.1:8b';
my $limit;              # stop after this many groups (bounded trial runs)
my $progress_every  = 1;
my $sample_per_country;
my $sample_file     = 'strat_sample.json';
my $macrostrat_unmatched;
my $view;   # override StratReader's default pinned v1_strat_names_view
my $llm_backend     = 'ollama';
my ($price_input, $price_output);
my $s2_interval = 2;   # min seconds between Semantic Scholar requests
my $retry_errors;
my $retry_range;
my $api_url;
my ($rows_file, $interval_file);
my $web_search_pass;
my $geolex_pass;
my $web_search_limit = 8;
my $web_search_names;   # cap on how many Not-found names one --web-search-pass run tries
# Default to thinking OFF (2026-11-21 user decision, after the real
# 50-group/73-name A/B sample run documented in CLAUDE.md showed --no-thinking
# ~3.7x faster and ~35% fewer total tokens with no observed quality
# regression): --thinking is the new explicit opt-IN to turn the old
# thinking-on behavior back on; --no-thinking is kept as a no-op synonym for
# the (now default) off state, so existing commands/scripts using it still work.
my $no_thinking = 1;

# --no-thinking live testing (2026-11-20, see CLAUDE.md) caught the model
# occasionally needing more than the default 6 tool-calling rounds to
# converge without its usual extended reasoning -- it leans on more
# sequential lookup_age calls to double-check itself instead, and hit the
# round cap at least once in testing. Bumped whenever thinking is actually
# off (now the default); --thinking restores the shared default of 6.
my $NO_THINKING_MAX_TOOL_ROUNDS = 20;

GetOptions(
  'out=s'                => \$out,
  'checkpoint=s'         => \$checkpoint_path,
  'exceptions=s'         => \$exceptions_path,
  'model=s'              => \$model,
  'limit=i'              => \$limit,
  'progress-every=i'     => \$progress_every,
  'sample-per-country=i' => \$sample_per_country,
  'sample-file=s'        => \$sample_file,
  'macrostrat-unmatched' => \$macrostrat_unmatched,
  'view=s'               => \$view,
  'llm-backend=s'        => \$llm_backend,
  'api-url=s'            => \$api_url,
  'no-thinking'          => \$no_thinking,          # now the default; kept for compatibility
  'thinking'             => sub { $no_thinking = 0 }, # explicit opt-in to the old thinking-on behavior
  's2-interval=f'         => \$s2_interval,
  'price-input=f'        => \$price_input,
  'price-output=f'       => \$price_output,
  'retry-errors'         => \$retry_errors,
  'retry-range=s'        => \$retry_range,
  'rows-file=s'          => \$rows_file,
  'interval-file=s'      => \$interval_file,
  'web-search-pass'      => \$web_search_pass,
  'geolex-pass'          => \$geolex_pass,
  'web-search-limit=i'   => \$web_search_limit,
  'web-search-names=i'   => \$web_search_names,
) or die "usage: $0 [--out file.csv] [--checkpoint file] [--exceptions file] "
       . "[--model NAME] [--limit N] [--progress-every N] "
       . "[--sample-per-country N] [--sample-file file.json] "
       . "[--macrostrat-unmatched] [--view NAME] "
       . "[--llm-backend ollama|claude] [--api-url URL] [--thinking] "
       . "[--s2-interval SECONDS] "
       . "[--price-input \$/MTok] [--price-output \$/MTok] "
       . "[--retry-errors] [--retry-range MIN:MAX] "
       . "[--rows-file file.json] [--interval-file file.json] "
       . "[--web-search-pass] [--web-search-limit N] [--web-search-names N] [--geolex-pass]\n";

die "--s2-interval must be >= 0\n" if $s2_interval < 0;

die "--web-search-limit must be 1-20 (Brave's maximum)\n"
  if $web_search_limit < 1 || $web_search_limit > 20;
die "--web-search-pass is mutually exclusive with --retry-errors/--retry-range\n"
  if $web_search_pass && ($retry_errors || defined $retry_range);
die "--geolex-pass is mutually exclusive with --web-search-pass/--retry-errors/--retry-range\n"
  if $geolex_pass && ($web_search_pass || $retry_errors || defined $retry_range);

die "--llm-backend must be 'ollama' or 'claude', got '$llm_backend'\n"
  unless $llm_backend eq 'ollama' || $llm_backend eq 'claude';
$model = 'claude-sonnet-5' if $llm_backend eq 'claude' && $model eq 'llama3.1:8b';

# Cached pricing (see CLAUDE.md) -- $/MTok [input, output]. Only used for the
# end-of-run cost estimate when --price-input/--price-output aren't given.
my %DEFAULT_PRICE = (
  'claude-sonnet-5'  => [2, 10],
  'claude-haiku-4-5' => [1, 5],
  'claude-opus-5'    => [5, 25],
);

die "--retry-errors and --retry-range are mutually exclusive\n" if $retry_errors && defined $retry_range;
my $retry_mode = $retry_errors || defined $retry_range;

die "--macrostrat-unmatched and --sample-per-country are mutually exclusive\n"
  if $macrostrat_unmatched && $sample_per_country;

sub _load_json_file {
  my ($path) = @_;
  # Raw bytes, not :encoding(UTF-8) -- JSON::PP::decode_json already does its
  # own UTF-8 decode of raw bytes; decoding twice (once via the filehandle
  # layer, once inside decode_json) mangles any non-ASCII character, the
  # same double-decode bug class documented elsewhere in this project
  # (StratStep1::_final_judgment and friends).
  open my $fh, '<:raw', $path or die "can't read $path: $!\n";
  local $/; my $json = <$fh>; close $fh;
  return JSON::PP::decode_json($json);
}

if ($web_search_pass || $geolex_pass) {
  my $pass_flag = $geolex_pass ? "--geolex-pass" : "--web-search-pass";
  my $pass_via  = $geolex_pass ? "Geolex.org" : "Brave Search";
  die "$pass_flag needs --out ($out) to already exist\n" unless -e $out;
  my @stratns = not_found_rows($out);
  splice(@stratns, $web_search_names) if defined $web_search_names && @stratns > $web_search_names;
  unless (@stratns) {
    print STDERR "No 'Not found' rows found in $out -- nothing to web-search.\n";
    exit 0;
  }
  print STDERR scalar(@stratns) . " 'Not found' name(s) will be tried via $pass_via: "
    . join(',', @stratns) . "\n";

  my @rows;
  if ($rows_file) {
    my $all_rows = _load_json_file($rows_file);
    my %want = map { $_ => 1 } @stratns;
    @rows = grep { $want{ $_->{stratn_no} } } @$all_rows;
  } else {
    @rows = StratReader->new(stratn_nos => \@stratns, ($view ? (view => $view) : ()))->rows;
  }

  my $db = $interval_file ? StratIntervalDB->new(rows => _load_json_file($interval_file)) : StratIntervalDB->new;
  my %backend_opts = (model => $model);
  $backend_opts{base_url} = $api_url if defined $api_url;
  if ($no_thinking) {
    $backend_opts{no_thinking}     = 1;
    $backend_opts{max_tool_rounds} = $NO_THINKING_MAX_TOOL_ROUNDS;
  }
  my $ollama = $llm_backend eq 'claude' ? StratClaude->new(%backend_opts) : StratOllama->new(%backend_opts);
  my $tools  = StratAgeTool::register_on($ollama, $db);
  my $brave  = $geolex_pass ? xdd_client(min_interval => 1) : brave_client(min_interval => 1);

  my %updates;
  my ($n, $n_confirmed) = (0, 0);
  for my $row (@rows) {
    my $rank_full = StratRank::rank_name($row->{rank});
    my $country   = StratCountry::country_info($row->{cc});
    my @terms     = StratCountry::country_terms($row->{cc});
    my $r = ($geolex_pass ? \&process_geolex : \&process_not_found)->(
      http => $brave, limit => $web_search_limit,
      stratn_no => $row->{stratn_no}, name => $row->{name}, rank_full => $rank_full,
      country_name => ($country ? $country->{name} : $row->{cc}), country_terms => \@terms,
      bottom => $row->{early_age}, top => $row->{late_age},
      ollama => $ollama, tools => $tools, db => $db,
    );
    if ($r->{status} eq 'valid') {
      $updates{ $row->{stratn_no} } = {
        classification          => 'Valid',
        age_suspect             => ($r->{age_suspect} ? 1 : 0),
        corrected_rank          => ($r->{rank_correction_candidate} // ''),
        bibliographic_reference => format_reference($r->{hit}),
      };
      $n_confirmed++;
    }
    $n++;
    print STDERR "webpass stratn_no=$row->{stratn_no} name=\"$row->{name}\" -> $r->{status}\n"
      if $n % $progress_every == 0;
  }
  update_rows($out, \%updates);
  print STDERR "Done. $n name(s) tried via $pass_via, $n_confirmed newly confirmed Valid. Output: $out\n";
  exit 0;
}

my $reader;
if ($rows_file) {
  # Offline/packaged mode (2026-10-15): every row needed is already sitting
  # in $rows_file (a static export, not a live query), so this never touches
  # the database at all -- the point, for a machine with no DB access.
  my $all_rows = _load_json_file($rows_file);
  print STDERR 'Loaded ' . scalar(@$all_rows) . " rows from $rows_file\n";
  if ($retry_mode) {
    die "--retry-errors/--retry-range needs --out ($out) to already exist\n" unless -e $out;
    my @groups;
    if ($retry_errors) {
      @groups = pipeline_error_groups($out);
      unless (@groups) {
        print STDERR "No pipeline_error rows found in $out -- nothing to retry.\n";
        exit 0;
      }
    } else {
      my ($lo, $hi) = split /:/, $retry_range;
      die "--retry-range needs MIN:MAX (got '$retry_range')\n" unless defined $hi && length $hi;
      my %all_groups = map { $_->{stratc_no} => 1 } @$all_rows;
      @groups = sort { $a <=> $b } grep { $_ >= $lo && $_ <= $hi && $all_groups{$_} } keys %all_groups;
      unless (@groups) {
        print STDERR "No groups from $rows_file fall within $retry_range -- nothing to retry.\n";
        exit 0;
      }
    }
    print STDERR scalar(@groups) . ' group(s) will be retried/redone: ' . join(',', @groups) . "\n";
    my %want = map { $_ => 1 } @groups;
    $reader = StratReader->new(rows => [ grep { $want{ $_->{stratc_no} } } @$all_rows ]);
  } else {
    $reader = StratReader->new(rows => $all_rows);
  }
} elsif ($retry_mode) {
  die "--retry-errors/--retry-range needs --out ($out) to already exist\n" unless -e $out;
  my @groups;
  if ($retry_errors) {
    @groups = pipeline_error_groups($out);
    unless (@groups) {
      print STDERR "No pipeline_error rows found in $out -- nothing to retry.\n";
      exit 0;
    }
    print STDERR scalar(@groups) . ' group(s) with a pipeline_error row will be retried: '
      . join(',', @groups) . "\n";
  } else {
    my ($lo, $hi) = split /:/, $retry_range;
    die "--retry-range needs MIN:MAX (got '$retry_range')\n" unless defined $hi && length $hi;
    die "--retry-range needs --sample-file ($sample_file) to already exist\n" unless -e $sample_file;
    my $all = _load_json_file($sample_file);
    @groups = sort { $a <=> $b } grep { $_ >= $lo && $_ <= $hi } @$all;
    unless (@groups) {
      print STDERR "No groups from $sample_file fall within $retry_range -- nothing to retry.\n";
      exit 0;
    }
    print STDERR scalar(@groups) . " group(s) in range $retry_range will be redone: "
      . join(',', @groups) . "\n";
  }
  $reader = StratReader->new(stratc_nos => \@groups, ($view ? (view => $view) : ()));
} elsif ($sample_per_country) {
  my $stratc_nos;
  if (-e $sample_file) {
    $stratc_nos = _load_json_file($sample_file);
    print STDERR 'Loaded existing sample (' . scalar(@$stratc_nos) . " groups) from $sample_file\n";
  } else {
    $stratc_nos = sample_stratc_nos($sample_per_country, $view ? (view => $view) : ());
    open my $fh, '>', $sample_file or die "can't write $sample_file: $!\n";
    print $fh JSON::PP->new->canonical->encode($stratc_nos);
    close $fh;
    print STDERR 'Sampled ' . scalar(@$stratc_nos)
      . " concept groups (~$sample_per_country/country), saved to $sample_file\n";
  }
  $reader = StratReader->new(stratc_nos => $stratc_nos, ($view ? (view => $view) : ()));
} elsif ($macrostrat_unmatched) {
  my $stratc_nos;
  if (-e $sample_file) {
    $stratc_nos = _load_json_file($sample_file);
    print STDERR 'Loaded existing group list (' . scalar(@$stratc_nos) . " groups) from $sample_file\n";
  } else {
    $stratc_nos = macrostrat_unmatched_groups($view ? (view => $view) : ());
    open my $fh, '>', $sample_file or die "can't write $sample_file: $!\n";
    print $fh JSON::PP->new->canonical->encode($stratc_nos);
    close $fh;
    print STDERR 'Found ' . scalar(@$stratc_nos)
      . " concept groups with zero Macrostrat matches, saved to $sample_file\n";
  }
  $reader = StratReader->new(stratc_nos => $stratc_nos, ($view ? (view => $view) : ()));
} else {
  $reader = StratReader->new($view ? (view => $view) : ());
}
my $db = $interval_file ? StratIntervalDB->new(rows => _load_json_file($interval_file)) : StratIntervalDB->new;
my %backend_opts = (model => $model);
$backend_opts{base_url} = $api_url if defined $api_url;
if ($no_thinking) {
  $backend_opts{no_thinking}     = 1;
  $backend_opts{max_tool_rounds} = $NO_THINKING_MAX_TOOL_ROUNDS;
}
my $ollama = $llm_backend eq 'claude' ? StratClaude->new(%backend_opts) : StratOllama->new(%backend_opts);
my $tools  = StratAgeTool::register_on($ollama, $db);
my $s2     = s2_client(min_interval => $s2_interval);
my $xdd    = xdd_client(min_interval => 1);

my $checkpoint = $retry_mode ? undef : load_checkpoint($checkpoint_path);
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
  my $finalized = reconcile_group($raw, suffix_classes => $shared{suffix_classes});
  if ($retry_mode) {
    close $writer->{fh};                    # flush before we reopen the same path to purge
    purge_group($out, $stratc_no);
    $writer = open_writer($out);
  }
  write_group($writer, $stratc_no, $finalized);
  save_checkpoint($checkpoint_path, $stratc_no) unless $retry_mode;
  save_exceptions($exceptions_path, $exceptions);

  $n_groups++; $n_names += @group;
  if ($n_groups % $progress_every == 0) {
    my $usage_note = '';
    if ($llm_backend eq 'claude') {
      my $u = $ollama->usage;
      $usage_note = "  tokens_in=$u->{input_tokens} tokens_out=$u->{output_tokens}";
    }
    print STDERR "stratc_no=$stratc_no  groups=$n_groups  names=$n_names$usage_note\n";
  }
  last if defined $limit && $n_groups >= $limit;
}

close $writer->{fh};
print STDERR "Done. $n_groups groups / $n_names names processed this run. Output: $out\n";

if ($llm_backend eq 'claude') {
  my $u = $ollama->usage;
  print STDERR sprintf("Claude usage: input=%d output=%d cache_write=%d cache_read=%d\n",
    @{$u}{qw(input_tokens output_tokens cache_creation_input_tokens cache_read_input_tokens)});
  my $pi = $price_input  // ($DEFAULT_PRICE{$model} ? $DEFAULT_PRICE{$model}[0] : undef);
  my $po = $price_output // ($DEFAULT_PRICE{$model} ? $DEFAULT_PRICE{$model}[1] : undef);
  if (defined $pi && defined $po) {
    printf STDERR "Estimated cost: \$%.4f (at \$%s/\$%s per MTok for %s)\n",
      $ollama->estimated_cost(input_per_mtok => $pi, output_per_mtok => $po), $pi, $po, $model;
  } else {
    print STDERR "No pricing known for '$model' -- pass --price-input/--price-output for a cost estimate.\n";
  }
}
