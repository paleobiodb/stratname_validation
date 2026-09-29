# Written by Claude, under the guidance of Michael McClennen.
use strict; use warnings;
use Test::More;
use FindBin; use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StratIntervalDB;
use StratOllama;
use StratAgeTool qw(tool_schema call_lookup_age register_on);

my $db = StratIntervalDB->new(rows => [
  { interval_name => 'Campanian', bottom_age => 83.6, top_age => 72.2, scale_no => 1 },
]);

# tool_schema
my $s = tool_schema();
is($s->{type}, 'function');
is($s->{function}{name}, 'lookup_age');
is_deeply($s->{function}{parameters}{required}, ['interval_name'], 'interval_name required');
ok(exists $s->{function}{parameters}{properties}{interval_name}, 'declares interval_name property');

# call_lookup_age: hit
is_deeply(call_lookup_age($db, { interval_name => 'Campanian' }),
  { found => 1, interval_name => 'Campanian', bottom_age => 83.6, top_age => 72.2 },
  'hit returns found=>1 plus the looked-up range');

# call_lookup_age: miss (misspelled/hallucinated name) -- clean, non-fatal result
is_deeply(call_lookup_age($db, { interval_name => 'Campanianx' }),
  { found => 0, error => "no match found for interval 'Campanianx'" },
  'miss is a clean non-match, not a die');

# call_lookup_age: missing argument
is_deeply(call_lookup_age($db, {}), { found => 0, error => 'no interval_name given' },
  'missing argument handled cleanly too');

# register_on: wires lookup_age into a StratOllama client end-to-end
{
  my $round = 0;
  my $sent_tools;
  my $ollama = StratOllama->new(transport => sub {
    my ($url, $json) = @_;
    my $body = JSON::PP::decode_json($json);
    $round++;
    if ($round == 1) {
      $sent_tools = $body->{tools};
      return { status => 200, content => JSON::PP::encode_json({ message => { role => 'assistant', content => '',
        tool_calls => [{ function => { name => 'lookup_age', arguments => { interval_name => 'Campanian' } } }] } }) };
    }
    return { status => 200, content => JSON::PP::encode_json({ message => { role => 'assistant', content => 'done' } }) };
  });
  my $tool_schemas = register_on($ollama, $db);
  is_deeply($tool_schemas, [tool_schema()], 'register_on returns the tool schema list');
  is($ollama->run([{ role => 'user', content => 'age of Campanian?' }], $tool_schemas), 'done',
    'full round trip: schema advertised, tool call dispatched to StratIntervalDB');
  is_deeply($sent_tools, [tool_schema()], 'schema was actually sent on the wire');
}

done_testing;
