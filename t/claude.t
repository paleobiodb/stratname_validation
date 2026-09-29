# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratClaude;

sub resp200 { { status => 200, content => JSON::PP->new->utf8->encode($_[0]) } }

# chat(): builds the right request, extracts system out of messages[], decodes usage
{
  my @sent;
  my $c = StratClaude->new(model => 'claude-sonnet-5', api_key => 'sk-test', transport => sub {
    push @sent, [@_];
    resp200({ content => [{ type => 'text', text => 'hi there' }],
              usage => { input_tokens => 10, output_tokens => 4 } });
  });
  my $r = $c->chat([{ role => 'system', content => 'be terse' }, { role => 'user', content => 'hello' }]);
  is($r->{message}{content}, 'hi there', 'response translated to the shared {message} shape');
  is($sent[0][0], 'https://api.anthropic.com/v1/messages');
  my $body = JSON::PP->new->utf8->decode($sent[0][1]);
  is($body->{model}, 'claude-sonnet-5');
  is($body->{system}, 'be terse', 'system message extracted from messages[] to the top-level field');
  is_deeply($body->{messages}, [{ role => 'user', content => 'hello' }], 'system message not duplicated in messages[]');
  ok(!exists $body->{tools});
  is_deeply($c->usage, { input_tokens => 10, output_tokens => 4,
    cache_creation_input_tokens => 0, cache_read_input_tokens => 0 }, 'usage accumulated from the real response');
}

# chat(): tools translated from {type=>function,function=>{...}} to Claude's
# flatter {name,description,input_schema}; a tool_use block becomes tool_calls
{
  my @sent;
  my $c = StratClaude->new(api_key => 'sk-test', transport => sub {
    push @sent, [@_];
    resp200({ content => [{ type => 'tool_use', id => 'toolu_1', name => 'lookup_age',
                             input => { interval_name => 'Campanian' } }],
              usage => { input_tokens => 1, output_tokens => 1 } });
  });
  my $r = $c->chat([{ role => 'user', content => 'x' }],
    [{ type => 'function', function => { name => 'lookup_age', description => 'd',
                                          parameters => { type => 'object', properties => {} } } }]);
  my $body = JSON::PP->new->utf8->decode($sent[0][1]);
  is_deeply($body->{tools}, [{ name => 'lookup_age', description => 'd',
                                input_schema => { type => 'object', properties => {} } }]);
  is_deeply($r->{message}{tool_calls},
    [{ id => 'toolu_1', function => { name => 'lookup_age', arguments => { interval_name => 'Campanian' } } }]);
}

# chat(): format wraps into output_config.format and additionalProperties:false
# is injected (Claude's structured-outputs requirement, not needed by Ollama's
# schemas as originally written)
{
  my @sent;
  my $c = StratClaude->new(api_key => 'sk-test', transport => sub {
    push @sent, [@_];
    resp200({ content => [{ type => 'text', text => '{"ok":true}' }], usage => {} });
  });
  $c->chat([{ role => 'user', content => 'x' }], undef,
    format => { type => 'object', properties => { ok => { type => 'boolean' } }, required => ['ok'] });
  my $body = JSON::PP->new->utf8->decode($sent[0][1]);
  is($body->{output_config}{format}{type}, 'json_schema');
  is($body->{output_config}{format}{schema}{additionalProperties}, JSON::PP::false);
}

# chat(): non-200 and bad JSON both die
{
  my $c = StratClaude->new(api_key => 'sk-test', transport => sub { { status => 500, content => 'boom' } });
  eval { $c->chat([{ role => 'user', content => 'x' }]) };
  like($@, qr/Claude API HTTP 500/, 'non-200 dies');

  $c = StratClaude->new(api_key => 'sk-test', transport => sub { { status => 200, content => 'not json' } });
  eval { $c->chat([{ role => 'user', content => 'x' }]) };
  like($@, qr/bad JSON/, 'bad JSON dies');
}

# estimated_cost: straightforward $/MTok math over accumulated usage
{
  my $c = StratClaude->new(api_key => 'sk-test', transport => sub {
    resp200({ content => [{ type => 'text', text => 'ok' }], usage => { input_tokens => 1_000_000, output_tokens => 500_000 } });
  });
  $c->chat([{ role => 'user', content => 'x' }]);
  is($c->estimated_cost(input_per_mtok => 2, output_per_mtok => 10), 2 * 1 + 10 * 0.5, 'cost = $2 + $5 = $7');
}

# run() (inherited from StratOllama): the full tool-calling loop works over
# Claude's wire shapes -- tool_use dispatched, tool_result correlated by
# tool_use_id, and multiple parallel tool calls are coalesced into ONE user
# message with multiple tool_result blocks.
{
  my @sent;
  my $round = 0;
  my $c = StratClaude->new(api_key => 'sk-test', transport => sub {
    my ($url, $json) = @_;
    $round++;
    push @sent, JSON::PP->new->utf8->decode($json);
    if ($round == 1) {
      return resp200({ content => [
        { type => 'tool_use', id => 'toolu_a', name => 'lookup_age', input => { interval_name => 'Campanian' } },
        { type => 'tool_use', id => 'toolu_b', name => 'lookup_age', input => { interval_name => 'Maastrichtian' } },
      ], usage => {} });
    }
    return resp200({ content => [{ type => 'text', text => 'done' }], usage => {} });
  });
  $c->register_tool('lookup_age', sub { { found => 1, name => $_[0]{interval_name} } });
  my $answer = $c->run([{ role => 'system', content => 'sys' }, { role => 'user', content => 'q' }],
    [{ type => 'function', function => { name => 'lookup_age', parameters => {} } }]);
  is($answer, 'done');
  is($round, 2, 'two round trips: one tool round, one final answer');

  my $second_call_msgs = $sent[1]{messages};
  # user question, assistant tool_use turn, one coalesced user message with
  # both tool_result blocks -- never split across two user messages
  is(scalar(@$second_call_msgs), 3, 'tool results coalesced into a single message, not two');
  my $tool_msg = $second_call_msgs->[-1];
  is($tool_msg->{role}, 'user');
  is(scalar(@{ $tool_msg->{content} }), 2, 'both tool_result blocks present');
  is($tool_msg->{content}[0]{type}, 'tool_result');
  is($tool_msg->{content}[0]{tool_use_id}, 'toolu_a', 'tool_use_id correlates back to the right call');
  is($tool_msg->{content}[1]{tool_use_id}, 'toolu_b');
  is($sent[1]{system}, 'sys', 'system message still carried on the follow-up call');
}

done_testing;
