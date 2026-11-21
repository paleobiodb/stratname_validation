package StratClaude;
# Written by Claude, under the guidance of Michael McClennen.
# Claude API backend, as a drop-in alternative to StratOllama (built to get a
# real, measured cost estimate for the full ~27,000-name run, and to sidestep
# the local CPU/memory ceiling entirely -- see CLAUDE.md's Performance
# finding). Same external interface as StratOllama (new/register_tool/chat/run)
# so every other module (StratStep1, StratStep2, StratWrongCountry,
# StratPositionalModifier) works unchanged regardless of which backend the
# caller constructs.
#
# Subclasses StratOllama and overrides only `new` and `chat` -- `run`'s
# tool-calling loop (StratOllama.pm) is written purely in terms of the shared
# internal message shape (see below) and `$self->chat(...)`, so it's inherited
# verbatim: both backends drive an identical loop, which matters for a fair
# apples-to-apples comparison between them.
#
# Perl has no official Anthropic SDK, so this talks to the Messages API via
# raw HTTP (HTTP::Tiny + JSON::PP), per the claude-api skill's routing rule
# for languages without an SDK.
#
# Internal message shape (shared with StratOllama, translated to/from Claude's
# wire format here): {role=>system|user|assistant, content=>"..."},
# {role=>assistant, content=>"...", tool_calls=>[{id=>,function=>{name=>,arguments=>}}]},
# {role=>tool, tool_use_id=>, content=>"<JSON string>"}.
use strict; use warnings;
our @ISA = ('StratOllama');
use HTTP::Tiny; use JSON::PP;
use StratOllama;

my $API_VERSION = '2023-06-01';

# new(model => 'claude-sonnet-5', api_key => $ENV{ANTHROPIC_API_KEY},
#     max_tokens => 4096, max_tool_rounds => 6,
#     transport => sub($url, $json_body) -> {status, content})
sub new {
  my ($class, %o) = @_;
  my $ua      = HTTP::Tiny->new(agent => 'strat-verify/0.1', timeout => 600);
  my $api_key = $o{api_key} // $ENV{ANTHROPIC_API_KEY};
  my $self = bless {
    model           => 'claude-sonnet-5',
    base_url        => 'https://api.anthropic.com',
    max_tokens      => 4096,
    max_tool_rounds => 6,
    api_key         => $api_key,
    no_thinking     => 0,   # send reasoning_effort=none with every request (thinking
                             # off for proxy-served thinking models, e.g. Qwen3 on CHTC)
    transport       => sub {
      my ($url, $body) = @_;
      my $r = $ua->post($url, { headers => {
        'content-type'      => 'application/json',
        'x-api-key'         => $api_key,
        'anthropic-version' => $API_VERSION,
      }, content => $body });
      return { status => $r->{status}, content => $r->{content} };
    },
    tools => {},
    usage => { input_tokens => 0, output_tokens => 0,
               cache_creation_input_tokens => 0, cache_read_input_tokens => 0 },
    %o,
  }, $class;
  # Strip any trailing slash(es) from a user-supplied base_url (e.g.
  # --api-url given as "https://host/" rather than "https://host") --
  # chat() below builds "$base_url/v1/messages" unconditionally, so a
  # trailing slash produces a double-slash URL that 404s on at least one
  # real proxy (caught live 2026-10-19 against a LiteLLM-fronted model).
  $self->{base_url} =~ s{/+$}{};
  return $self;
}

# usage() -> a snapshot of accumulated token counts across every chat() call
# this instance has made (Anthropic's own reported usage, not an estimate).
sub usage { return { %{ $_[0]->{usage} } } }

# estimated_cost(input_per_mtok => $, output_per_mtok => $) -> dollars.
# A rough estimate: cache creation/read tokens are folded in as plain input
# tokens (cache reads are actually cheaper and cache writes slightly pricier
# per real Anthropic pricing, but this project's system prompts are small
# enough that the difference is a minor correction, not the headline number).
sub estimated_cost {
  my ($self, %price) = @_;
  my $u = $self->{usage};
  my $input_equiv = $u->{input_tokens} + $u->{cache_creation_input_tokens} + $u->{cache_read_input_tokens};
  return ($input_equiv * ($price{input_per_mtok} // 0) + $u->{output_tokens} * ($price{output_per_mtok} // 0))
       / 1_000_000;
}

sub _accumulate_usage {
  my ($self, $usage) = @_;
  return unless $usage;
  $self->{usage}{$_} += ($usage->{$_} // 0)
    for qw(input_tokens output_tokens cache_creation_input_tokens cache_read_input_tokens);
}

# Claude has no "system" role message -- system content is a top-level
# request field. Multiple system messages (shouldn't normally happen) are
# just concatenated. Consecutive `tool` messages are coalesced into a single
# Claude user message with multiple tool_result blocks -- returning them
# split across messages is documented to silently discourage parallel tool
# calls.
sub _to_claude_messages {
  my ($messages) = @_;
  my (@out, $system, $coalescing);
  for my $m (@$messages) {
    if ($m->{role} eq 'system') {
      $system = defined $system ? "$system\n\n$m->{content}" : $m->{content};
      $coalescing = 0;
      next;
    }
    if ($m->{role} eq 'tool') {
      my $block = { type => 'tool_result', tool_use_id => $m->{tool_use_id}, content => $m->{content} };
      if ($coalescing) { push @{ $out[-1]{content} }, $block }
      else              { push @out, { role => 'user', content => [$block] }; $coalescing = 1 }
      next;
    }
    $coalescing = 0;
    if ($m->{role} eq 'assistant' && $m->{tool_calls} && @{ $m->{tool_calls} }) {
      my @blocks;
      push @blocks, { type => 'text', text => $m->{content} } if length($m->{content} // '');
      push @blocks, map { { type => 'tool_use', id => $_->{id},
                             name => $_->{function}{name}, input => $_->{function}{arguments} } }
                    @{ $m->{tool_calls} };
      push @out, { role => 'assistant', content => \@blocks };
      next;
    }
    push @out, { role => $m->{role}, content => $m->{content} };
  }
  return ($system, \@out);
}

sub _to_claude_tools {
  my ($tools) = @_;
  return [ map {
    my $fn = $_->{function} // $_;
    { name => $fn->{name}, description => $fn->{description}, input_schema => $fn->{parameters} }
  } @$tools ];
}

# Claude's structured outputs require additionalProperties:false on every
# object in the schema. The schemas already written for Ollama (StratStep1's
# JUDGE_SCHEMA, StratStep2's CANDIDATES_SCHEMA/PICK_SCHEMA, StratWrongCountry's
# SAME_UNIT_SCHEMA) don't set it, since Ollama's format-constrained generation
# doesn't require it -- rather than edit every schema, patch it in here, once,
# for whatever schema a caller hands to `format`.
sub _tighten_schema {
  my ($schema) = @_;
  return $schema unless ref $schema eq 'HASH';
  my %copy = %$schema;
  if (($copy{type} // '') eq 'object') {
    $copy{additionalProperties} = JSON::PP::false unless exists $copy{additionalProperties};
    $copy{properties} = { map { $_ => _tighten_schema($copy{properties}{$_}) } keys %{ $copy{properties} || {} } }
      if $copy{properties};
  }
  $copy{items} = _tighten_schema($copy{items}) if ($copy{type} // '') eq 'array' && $copy{items};
  return \%copy;
}

sub _from_claude_response {
  my ($resp) = @_;
  my (@tool_calls, $text);
  $text = '';
  for my $block (@{ $resp->{content} || [] }) {
    if    ($block->{type} eq 'text')     { $text .= $block->{text} }
    elsif ($block->{type} eq 'tool_use') {
      push @tool_calls, { id => $block->{id}, function => { name => $block->{name}, arguments => $block->{input} } };
    }
  }
  return { message => { role => 'assistant', content => $text,
                         (@tool_calls ? (tool_calls => \@tool_calls) : ()) } };
}

# chat(\@messages, \@tool_schemas, format => $json_schema) -> decoded response
# hashref, translated into the same {message=>{role,content,tool_calls}} shape
# StratOllama::chat returns, so the inherited run() works unmodified. Unlike
# Ollama, Claude natively supports `tools` and `format` (output_config.format)
# together in one request (documented, not a workaround) -- this project's
# callers never actually ask for both at once, so that's moot here either way.
sub chat {
  my ($self, $messages, $tool_schemas, %o) = @_;
  my ($system, $claude_msgs) = _to_claude_messages($messages);
  my $body = { model => $self->{model}, max_tokens => $self->{max_tokens}, messages => $claude_msgs };
  $body->{reasoning_effort} = 'none' if $self->{no_thinking};
  $body->{system} = $system if defined $system && length $system;
  $body->{tools}  = _to_claude_tools($tool_schemas) if $tool_schemas && @$tool_schemas;
  $body->{output_config} = { format => { type => 'json_schema', schema => _tighten_schema($o{format}) } }
    if $o{format};
  my $json = JSON::PP->new->utf8->canonical->encode($body);
  my $r = $self->{transport}->("$self->{base_url}/v1/messages", $json);
  die "Claude API HTTP $r->{status}: " . ($r->{content} // '') . "\n" unless ($r->{status} // 0) == 200;
  my $data = eval { JSON::PP->new->utf8->decode($r->{content}) };
  die "bad JSON from Claude API: $@" unless defined $data;
  $self->_accumulate_usage($data->{usage});
  return _from_claude_response($data);
}

1;
