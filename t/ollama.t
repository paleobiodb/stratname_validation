# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratOllama;

sub resp200 { { status => 200, content => JSON::PP->new->utf8->encode($_[0]) } }

# chat(): builds the right request body and decodes the response
{
  my @sent;
  my $c = StratOllama->new(model => 'llama3.1:8b', transport => sub {
    push @sent, [@_];
    resp200({ message => { role => 'assistant', content => 'hi there' } });
  });
  my $r = $c->chat([{ role => 'user', content => 'hello' }]);
  is($r->{message}{content}, 'hi there', 'decodes response');
  is($sent[0][0], 'http://localhost:11434/api/chat', 'default base_url/endpoint');
  my $body = JSON::PP->new->utf8->decode($sent[0][1]);
  is($body->{model}, 'llama3.1:8b');
  ok(!$body->{stream}, 'stream disabled');
  is_deeply($body->{messages}, [{ role => 'user', content => 'hello' }]);
  ok(!exists $body->{tools}, 'no tools key when none given');
}

# chat(): tools included when given; non-200 and bad JSON both die
{
  my $c = StratOllama->new(transport => sub { resp200({ message => {} }) });
  my @sent;
  $c->{transport} = sub { push @sent, [@_]; resp200({ message => {} }) };
  $c->chat([{ role => 'user', content => 'x' }], [{ type => 'function' }]);
  my $body = JSON::PP->new->utf8->decode($sent[0][1]);
  is_deeply($body->{tools}, [{ type => 'function' }], 'tools forwarded');

  $c = StratOllama->new(transport => sub { { status => 500, content => 'boom' } });
  eval { $c->chat([]) }; like($@, qr/Ollama HTTP 500/, 'non-200 dies');

  $c = StratOllama->new(transport => sub { { status => 200, content => 'not json' } });
  eval { $c->chat([]) }; like($@, qr/bad JSON/, 'bad JSON dies');
}

# run(): no tool_calls -> returns content straight away, one round trip
{
  my $rounds = 0;
  my $c = StratOllama->new(transport => sub {
    $rounds++;
    resp200({ message => { role => 'assistant', content => 'the answer' } });
  });
  is($c->run([{ role => 'user', content => 'q' }]), 'the answer');
  is($rounds, 1, 'single round when no tool call is requested');
}

# run(): dispatches a tool call, appends assistant+tool messages, calls again
{
  my @seen_args;
  my $round = 0;
  my $c = StratOllama->new(transport => sub {
    my ($url, $json) = @_;
    $round++;
    my $body = JSON::PP->new->utf8->decode($json);
    push @seen_args, $body->{messages};
    if ($round == 1) {
      return resp200({ message => { role => 'assistant', content => '', tool_calls => [
        { function => { name => 'lookup_age', arguments => { interval_name => 'Campanian' } } },
      ] } });
    }
    return resp200({ message => { role => 'assistant', content => 'Campanian is 83.6-72.2 Ma' } });
  });
  $c->register_tool('lookup_age', sub {
    my ($args) = @_;
    is($args->{interval_name}, 'Campanian', 'tool handler receives decoded arguments');
    return { found => 1, interval_name => 'Campanian', bottom_age => 83.6, top_age => 72.2 };
  });
  my $answer = $c->run([{ role => 'user', content => 'age of Campanian?' }], [{ type => 'function' }]);
  is($answer, 'Campanian is 83.6-72.2 Ma', 'final answer after tool round trip');
  is($round, 2, 'two chat calls: one to request the tool, one after the result');
  my $second_call_msgs = $seen_args[1];
  is($second_call_msgs->[1]{role}, 'assistant', 'assistant tool_calls message replayed');
  is($second_call_msgs->[2]{role}, 'tool', 'tool result message appended');
  my $tool_result = JSON::PP->new->utf8->decode($second_call_msgs->[2]{content});
  is_deeply($tool_result, { found => 1, interval_name => 'Campanian', bottom_age => 83.6, top_age => 72.2 });
}

# run(): unregistered tool name -> clean found=>0, not a die
{
  my $round = 0;
  my $tool_result;
  my $c = StratOllama->new(transport => sub {
    my ($url, $json) = @_;
    $round++;
    if ($round == 1) {
      return resp200({ message => { role => 'assistant', content => '', tool_calls => [
        { function => { name => 'nonexistent_tool', arguments => {} } },
      ] } });
    }
    my $body = JSON::PP->new->utf8->decode($json);
    $tool_result = JSON::PP->new->utf8->decode($body->{messages}[-1]{content});
    return resp200({ message => { role => 'assistant', content => 'ok' } });
  });
  is($c->run([{ role => 'user', content => 'q' }]), 'ok');
  is_deeply($tool_result, { found => 0, error => "no such tool 'nonexistent_tool'" },
    'unregistered tool gets a clean non-fatal error result');
}

# run(): model keeps calling tools forever -> dies with a distinct error, not silently
{
  my $c = StratOllama->new(max_tool_rounds => 3, transport => sub {
    resp200({ message => { role => 'assistant', content => '', tool_calls => [
      { function => { name => 'lookup_age', arguments => { interval_name => 'x' } } },
    ] } });
  });
  $c->register_tool('lookup_age', sub { { found => 0, error => 'no match' } });
  eval { $c->run([{ role => 'user', content => 'q' }]) };
  like($@, qr/gave up after 3 tool-calling rounds/, 'gives up rather than looping forever');
}

done_testing;
