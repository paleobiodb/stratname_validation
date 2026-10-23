package StratPipeline;
# Written by Claude, under the guidance of Michael McClennen.
# Per-name orchestration (plan Section 2/4): ties the positional-modifier
# both-forms check, Step 1 (+1b retry), Wrong Country, and Step 2 together into
# the single "raw result" StratGroupReconcile needs for its end-of-group pass.
# Doesn't decide anything group-wide itself (no sibling-rescue, no Invalid-rank,
# no final documentation call) -- that's StratGroupReconcile's job, once every
# member of the concept group has gone through process_name.
use strict; use warnings;
use Time::HiRes ();
use StratLang;
use StratRank;
use StratCountry;
use StratSearch qw(hits_for_candidate);
use StratStep1 qw(verify_step1 fetch_doi_hits);
use StratStep2 qw(verify_step2);
use StratPositionalModifier;
use StratWrongCountry qw(determine_wrong_country);
use Exporter 'import';
our @EXPORT_OK = qw(process_name run_group);

# process_name(stratn_no, name, rank, cc, early_age, late_age, rank_mode,
#   doi => $doi (strat_names_view's own cited-paper DOI(s) for this row, ''/
#     undef for most rows -- see the DOI preliminary check in _process_name),
#   siblings => [ {name=>,confirmed=>}, ... ], sibling_ccs => [...],
#   ollama, tools, db, s2_http, xdd_http, exceptions => \%exceptions (mutated
#   in place when a positional-modifier name is newly confirmed),
#   suffix_classes => [ [...], ... ])
# -> { stratn_no, name, rank, rank_full, rank_mode, raw_status =>
#        'valid'|'misspelling'|'additional_name'|'wrong_country'|'unresolved'|
#        'pipeline_error',
#      ...evidence fields depending on raw_status... }
# 'additional_name' (2026-10-22): Step 2 confirmed a real literature name for
# this unit that's a TRANSLATION of the given name (a different language than
# the literature conventionally uses), not a misspelling of it -- see
# StratStep2::verify_step2. Carries the same target/citation shape as
# 'misspelling'.
# Never dies: any exception anywhere in the chain (a network failure that
# exhausted StratHTTP's retries, a DB hiccup, anything unexpected) is caught
# here and turned into raw_status => 'pipeline_error' with a `note` -- a single
# name's failure must not abort a 27,000-name batch run (Section 7's "pipeline
# error -- needs review" status, applied at the row level).
sub process_name {
  my (%a) = @_;
  # country_name is computed here too (not just inside _process_name, which
  # also needs it for its own ctx), so a pipeline_error row -- the die
  # catch below -- still carries it. StratCountry::country_info is a static
  # bundled-table lookup, never fails/blocks, safe unconditionally.
  my $country_info = StratCountry::country_info($a{cc});
  my %base = (stratn_no => $a{stratn_no}, name => $a{name}, rank => $a{rank},
              country_name => ($country_info ? $country_info->{name} : $a{cc}),
              rank_mode => $a{rank_mode});

  my $result = eval { _process_name(%a, base => \%base) };
  return $result unless $@;
  my $err = $@;
  return { %base, raw_status => 'pipeline_error', note => "process_name died: $err" };
}

sub _process_name {
  my (%a) = @_;
  my %base = %{ $a{base} };
  my $name       = $a{name};
  my $rank_full  = StratRank::rank_name($a{rank});
  my $country    = StratCountry::country_info($a{cc});
  my @terms      = StratCountry::country_terms($a{cc});
  my $bottom     = $a{early_age};
  my $top        = $a{late_age};
  $base{rank_full} = $rank_full;

  my %ctx = (
    bottom => $bottom, top => $top,
    country_name => ($country ? $country->{name} : $a{cc}), country_terms => \@terms,
    rank_full => $rank_full, rank_mode => $a{rank_mode},
    ollama => $a{ollama}, tools => $a{tools}, db => $a{db},
    s2_http => $a{s2_http}, xdd_http => $a{xdd_http},
    stratn_no => $a{stratn_no},   # for fetch_hits' per-query log line only
  );

  # DOI preliminary check (2026-10-06 user decision): strat_names_view's own
  # `doi` column, when non-empty, names the paper(s) actually cited when this
  # name was entered into the database. Before anything else -- even the
  # positional-modifier both-forms check -- try xDD restricted to just those
  # DOI(s), with the name (rank word included), rank, and given country as
  # query terms; one valid hit there is a cheaper, more directly relevant
  # confirmation than the broader searches below and settles the row outright.
  # Falling through on anything less than a clean 'valid' (a transient xDD
  # failure, no hits, or hits that don't actually confirm the name) is
  # deliberate -- this step is a shortcut, not a second source of truth, so a
  # miss here just means "proceed with the current pipeline" exactly as if it
  # had never run.
  my $doi = _normalize_doi_list($a{doi});
  if (defined $doi) {
    my $doi_search = StratRank::search_name($name, $rank_full);
    my @doi_hits = fetch_doi_hits($doi_search, $a{xdd_http}, doi => $doi,
      extra_terms => [ $ctx{country_name} ], stratn_no => $a{stratn_no},
      given_name => $name, filter_name => $doi_search);
    if (@doi_hits) {
      my $rdoi = verify_step1(%ctx, name => $doi_search, hits => \@doi_hits);
      if ($rdoi->{status} eq 'valid') {
        return { %base, raw_status => 'valid', hit => $rdoi->{hit}, age_suspect => $rdoi->{age_suspect},
                 rank_stated_in_hit => $rdoi->{rank_stated_in_hit},
                 rank_correction_candidate => $rdoi->{rank_correction_candidate} };
      }
    }
  }

  if (StratLang::find_positional_modifier($name)) {
    my $mr = StratPositionalModifier::check_both_forms(%ctx, name => $name,
      exceptions => $a{exceptions}, s2_http => $a{s2_http}, xdd_http => $a{xdd_http},
      hits_for => $a{hits_for});

    if ($mr->{status} eq 'valid_as_is') {
      StratPositionalModifier::add_exception($a{exceptions}, $name)
        if $mr->{add_to_exceptions} && $a{exceptions};
      my $res = $mr->{result};
      return { %base, raw_status => 'valid',
               hit                       => $res ? $res->{hit} : undef,
               age_suspect               => $res ? $res->{age_suspect} : 0,
               rank_stated_in_hit        => $res ? $res->{rank_stated_in_hit} : undef,
               rank_correction_candidate => $res ? $res->{rank_correction_candidate} : undef };
    }
    if ($mr->{status} eq 'misspelling') {
      return { %base, raw_status => 'misspelling', target => $mr->{target}, citation => $mr->{result}{hit} };
    }
    # 'unresolved': chain into Wrong Country / Step 2, using the GIVEN
    # (prefixed) form's own evidence -- $mr->{full} -- exactly as a plain
    # Step 1 call's result would be used below.
    return _after_step1(%a, base => \%base, ctx => \%ctx, step1 => $mr->{full});
  }

  my $search = StratRank::search_name($name, $rank_full);
  my @hits = $a{hits_for}
    ? $a{hits_for}->($search)
    : hits_for_candidate($search, s2_http => $a{s2_http}, xdd_http => $a{xdd_http},
        bottom => $bottom, top => $top, db => $a{db},
        stratn_no => $a{stratn_no}, given_name => $name, country_name => $ctx{country_name});
  my $r1 = verify_step1(%ctx, name => $search, hits => \@hits);

  if ($r1->{status} eq 'valid') {
    return { %base, raw_status => 'valid', hit => $r1->{hit}, age_suspect => $r1->{age_suspect},
             rank_stated_in_hit => $r1->{rank_stated_in_hit},
             rank_correction_candidate => $r1->{rank_correction_candidate} };
  }
  return _after_step1(%a, base => \%base, ctx => \%ctx, step1 => $r1);
}

# Shared continuation once a Step 1-shaped result (from either the plain path
# or the positional-modifier path's given form) came back anything other than
# 'valid': try Wrong Country if there's country_mismatch evidence, then Step 2.
sub _after_step1 {
  my (%a) = @_;
  my %base = %{ $a{base} };
  my %ctx  = %{ $a{ctx} };
  my $r1   = $a{step1};

  if ($r1->{country_mismatch} && @{ $r1->{country_mismatch} }) {
    my $wc = determine_wrong_country(
      name => $a{name}, rank_full => $ctx{rank_full}, bottom => $ctx{bottom}, top => $ctx{top},
      given_country_name => $ctx{country_name}, given_cc => $a{cc},
      country_mismatch => $r1->{country_mismatch},
      sibling_ccs => $a{sibling_ccs} // [], ollama => $a{ollama});

    # rank_correction_candidate (2026-10-23 user finding -- a real gap, not a
    # prior decision): the confirming hit's own stated rank, when it differs
    # from this row's given rank, now rides along on BOTH outcomes below --
    # previously computed by determine_wrong_country but then dropped here
    # without ever reaching the final result. For 'valid' (cross_border_rescue)
    # this needs no further change anywhere: StratGroupReconcile's existing
    # 'valid' branch already applies rank_correction_candidate generically,
    # for the ordinary given-country case -- reusing the same field name
    # means this flows through for free.
    return { %base, raw_status => 'wrong_country', countries => $wc->{countries}, hit => $wc->{hit},
             rank_correction_candidate => $wc->{rank_correction_candidate} }
      if $wc->{status} eq 'wrong_country';
    # A legitimate cross-border concept group (Section 11 Q18): this row gets
    # the same group-based "assume valid" rescue Step 2b uses for thin-
    # literature spelling siblings, not a Wrong Country flag.
    return { %base, raw_status => 'valid', cross_border_rescue => $wc->{matched_country}, hit => $wc->{hit},
             rank_correction_candidate => $wc->{rank_correction_candidate} }
      if $wc->{status} eq 'cross_border_rescue';
    # 'homonym' or 'none': falls through to Step 2 below.
  }

  my $r2 = verify_step2(
    name => $a{name}, cc => $a{cc}, bottom => $ctx{bottom}, top => $ctx{top},
    country_name => $ctx{country_name}, country_terms => $ctx{country_terms},
    rank_full => $ctx{rank_full}, rank_mode => $ctx{rank_mode},
    ollama => $a{ollama}, tools => $a{tools}, db => $a{db},
    s2_http => $a{s2_http}, xdd_http => $a{xdd_http}, hits_for => $a{hits_for},
    siblings => $a{siblings} // [], suffix_classes => $a{suffix_classes} // [],
    stratn_no => $a{stratn_no},
  );
  if ($r2->{status} eq 'valid') {
    # root_plus_rocktype (Section 2/11 Q13 extension, 2026-10-06): not a
    # correction, so no hit/citation -- same shape as any other bare Valid.
    return { %base, raw_status => 'valid', hit => undef, age_suspect => 0,
             rank_stated_in_hit => undef, rank_correction_candidate => undef };
  }
  if ($r2->{status} eq 'misspelling' || $r2->{status} eq 'additional_name') {
    return { %base, raw_status => $r2->{status}, target => $r2->{target}, citation => $r2->{citation},
             rank_stated_in_hit => $r2->{rank_stated_in_hit},
             rank_correction_candidate => $r2->{rank_correction_candidate} };
  }

  return { %base, raw_status => 'unresolved', rank_mismatch => $r1->{rank_mismatch} // [] };
}

sub _norm { my ($s) = @_; $s = lc($s // ''); $s =~ s/\s+/ /g; $s =~ s/^\s+|\s+$//g; return $s }

# _normalize_doi_list($raw) -> comma-separated DOI string for xDD's own `doi`
# parameter, or undef if $raw is empty/undef. strat_names_view's `doi` column
# holds one or more DOIs for the paper(s) cited when the name was entered;
# the exact separator when there's more than one wasn't confirmed, so this
# splits on any run of comma/semicolon/colon/whitespace rather than assuming
# one specific character -- safe either way, since a real DOI string itself
# never contains any of those.
sub _normalize_doi_list {
  my ($raw) = @_;
  return undef unless defined $raw && length $raw;
  my @dois = grep { length } split /[,;:\s]+/, $raw;
  return @dois ? join(',', @dois) : undef;
}

# run_group(\@rows, %shared) -> \@raw_results, ready for
# StratGroupReconcile::reconcile_group. \@rows is one concept group's rows
# (stratn_no, rank, name, cc, early_age, late_age); %shared carries everything
# common to the whole group (ollama, tools, db, s2_http, xdd_http, exceptions,
# suffix_classes, hits_for). Determines rank_mode per name here, since that
# needs the WHOLE group's rows (a name used at >1 distinct rank within the
# group is 'strict' for all its rows; used at exactly one rank is 'soft') --
# this is the one piece of "look at the whole group first" buffering the plan
# anticipates (Section 2), done before any per-row search, not a second pass
# over the dataset. `process_name`, if given in %shared, overrides the real
# per-name call (for tests); confirmed-so-far tracking (which siblings have
# already validated earlier in this same loop) is passed through for Step 2's
# suffix fast-path only -- a sibling not yet reached just doesn't get that
# shortcut, and is still caught correctly by StratGroupReconcile afterward.
sub run_group {
  my ($rows, %shared) = @_;
  my $process = delete $shared{process_name} // \&process_name;

  my %ranks_seen;
  for my $row (@$rows) { $ranks_seen{ _norm($row->{name}) }{ $row->{rank} } = 1 }

  my %confirmed;
  my @raw;
  for my $row (@$rows) {
    my $rank_mode = (keys %{ $ranks_seen{ _norm($row->{name}) } } > 1) ? 'strict' : 'soft';
    my @others    = grep { $_->{stratn_no} != $row->{stratn_no} } @$rows;
    my @siblings  = map { { name => $_->{name}, confirmed => $confirmed{ $_->{stratn_no} } ? 1 : 0 } } @others;
    my %seen_cc;
    my @sibling_ccs = grep { !$seen_cc{$_}++ } map { $_->{cc} } @others;

    my $t0 = Time::HiRes::time();
    my $r = $process->(
      stratn_no => $row->{stratn_no}, name => $row->{name}, rank => $row->{rank},
      cc => $row->{cc}, early_age => $row->{early_age}, late_age => $row->{late_age},
      doi => $row->{doi}, rank_mode => $rank_mode, siblings => \@siblings, sibling_ccs => \@sibling_ccs,
      %shared,
    );
    $r->{elapsed_seconds} = sprintf('%.1f', Time::HiRes::time() - $t0);
    $confirmed{ $row->{stratn_no} } = 1 if $r->{raw_status} eq 'valid';
    push @raw, $r;
  }
  return \@raw;
}

1;
