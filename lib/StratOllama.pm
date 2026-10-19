package StratOllama;
# Written by Claude, under the guidance of Michael McClennen.
# Minimal Ollama /api/chat client with a tool-calling loop (plan Section 6/7/11 Q3).
# Local calls aren't rate-limited and retries are cheap (Section 7) -- unlike
# StratHTTP (built for the paced, backoff-retried Semantic Scholar/xDD calls),
# this is a plain client with no pacing.
use strict; use warnings;
use HTTP::Tiny; use JSON::PP;
use Exporter 'import';
our @EXPORT_OK = ();

# new(model => 'llama3.1:8b', base_url => 'http://localhost:11434',
#     max_tool_rounds => 6, transport => sub($url, $json_body) -> {status, content})
sub new {
  my ($class, %o) = @_;
  my $ua = HTTP::Tiny->new(agent => 'strat-verify/0.1', timeout => 600);
  my $self = bless {
    model           => 'llama3.1:8b',
    base_url        => 'http://localhost:11434',
    max_tool_rounds => 6,  # safety cap (Section 7): don't loop forever on a model
                           # that keeps calling tools instead of answering
    transport       => sub {
      my ($url, $body) = @_;
      my $r = $ua->post($url, { headers => { 'content-type' => 'application/json' }, content => $body });
      return { status => $r->{status}, content => $r->{content} };
    },
    tools           => {},  # name => coderef($args_hashref) -> result hashref
    %o,
  }, $class;
  # Strip any trailing slash(es) from a user-supplied base_url -- chat()
  # below builds "$base_url/api/chat" unconditionally, so a trailing slash
  # produces a double-slash URL that can 404 on some servers/proxies (see
  # the identical fix in StratClaude.pm, caught live 2026-10-19).
  $self->{base_url} =~ s{/+$}{};
  return $self;
}

# register_tool($name, $handler) -- $handler->($args_hashref) -> result hashref
# sent back to the model as that tool call's JSON result.
sub register_tool {
  my ($self, $name, $handler) = @_;
  $self->{tools}{$name} = $handler;
  return $self;
}

# chat(\@messages, \@tool_schemas, format => $json_schema) -> decoded response
# hashref. One raw call, no tool-calling loop -- use run() for that. Don't pass
# both tools and format together: empirically (Ollama 0.34.4), a model offered a
# schema-constrained `format` alongside `tools` skips calling the tool and just
# fabricates a value satisfying the schema from memory -- exactly what the
# lookup_age tool exists to prevent (Section 11 Q3). Run the tool-calling loop
# first, and only add `format` on a later call once no more tool use is wanted.
sub chat {
  my ($self, $messages, $tool_schemas, %o) = @_;
  my $body = { model => $self->{model}, stream => JSON::PP::false, messages => $messages };
  $body->{tools} = $tool_schemas if $tool_schemas && @$tool_schemas;
  $body->{format} = $o{format} if $o{format};
  my $json = JSON::PP->new->utf8->canonical->encode($body);
  my $r = $self->{transport}->("$self->{base_url}/api/chat", $json);
  die "Ollama HTTP $r->{status}: " . ($r->{content} // '') . "\n" unless ($r->{status} // 0) == 200;
  my $data = eval { JSON::PP->new->utf8->decode($r->{content}) };
  die "bad JSON from Ollama: $@" unless defined $data;
  return $data;
}

# run(\@messages, \@tool_schemas, tool_log => \@log, messages_out => \@out)
# -> final assistant message content (string).
# Drives the tool-calling loop: sends messages+tools; if the response asks for
# tool calls, dispatches each to its registered handler (an unregistered tool
# name gets a clean found=>0 error, not a die -- same "not fatal" contract as
# StratAgeTool::call_lookup_age for a bad argument), appends the assistant's
# tool_calls message and a {role=>tool} result message per call, and calls again
# -- until the model answers with no further tool_calls. A model stuck calling
# tools instead of ever answering dies with a distinct error after
# max_tool_rounds, rather than looping forever or silently returning nothing.
# `tool_log`, if given, collects {tool,args,result} for every dispatched call --
# the authoritative, code-computed values (e.g. a lookup_age hit's real
# bottom_age/top_age), for a caller that wants to trust those over anything the
# model itself later restates in prose. `messages_out`, if given, is filled with
# the full transcript (including the final assistant message) so a caller can
# keep the conversation going, e.g. for a follow-up schema-constrained call.
sub run {
  my ($self, $messages, $tool_schemas, %o) = @_;
  my @msgs = @$messages;
  for my $round (1 .. $self->{max_tool_rounds}) {
    my $resp = $self->chat(\@msgs, $tool_schemas);
    my $msg = $resp->{message} or die "Ollama response had no message\n";
    my $calls = $msg->{tool_calls};
    unless ($calls && @$calls) {
      push @msgs, { role => 'assistant', content => $msg->{content} // '' };
      @{ $o{messages_out} } = @msgs if $o{messages_out};
      return $msg->{content};
    }
    push @msgs, { role => 'assistant', content => $msg->{content} // '', tool_calls => $calls };
    for my $call (@$calls) {
      my $fn     = $call->{function}{name};
      my $args   = $call->{function}{arguments} // {};
      my $handler = $self->{tools}{$fn};
      my $result  = $handler ? $handler->($args) : { found => 0, error => "no such tool '$fn'" };
      push @{ $o{tool_log} }, { tool => $fn, args => $args, result => $result } if $o{tool_log};
      # tool_use_id carried through even though Ollama's own wire format
      # doesn't need it (matching is implicit there) -- StratClaude (a
      # subclass reusing this same loop) needs it to correlate a tool_result
      # block back to the tool_use call it answers, and Ollama's chat()
      # simply ignores the extra key.
      push @msgs, { role => 'tool', tool_use_id => $call->{id},
                    content => JSON::PP->new->utf8->canonical->encode($result) };
    }
  }
  die "gave up after $self->{max_tool_rounds} tool-calling rounds without a final answer\n";
}

1;
