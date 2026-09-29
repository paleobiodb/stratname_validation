package StratAgeTool;
# Written by Claude, under the guidance of Michael McClennen.
# Ollama tool-calling contract for `lookup_age` (plan Section 11 Q3), wrapping
# StratIntervalDB. The LLM identifies which interval a hit's text refers to
# (language understanding); this tool supplies the real, looked-up numeric range
# rather than letting the model recall or compute one from memory.
# A bad/hallucinated interval name is not fatal (Section 7): the model gets back a
# clean "no match found" result and can try again or reason without the lookup,
# rather than the pipeline crashing or the call silently returning nothing.
use strict; use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(tool_schema call_lookup_age register_on);

# The tool definition to include in an Ollama chat request's `tools` array.
sub tool_schema {
  return {
    type     => 'function',
    function => {
      name        => 'lookup_age',
      description => 'Look up the numeric age range (in Ma) for a named geological '
        . 'time interval (era, period, epoch, or stage), e.g. "Campanian" or '
        . '"Cenozoic". Always use this instead of recalling an interval\'s age '
        . 'from memory.',
      parameters  => {
        type       => 'object',
        properties => {
          interval_name => {
            type        => 'string',
            description => 'The interval name as it appears in the literature, '
              . 'e.g. "Campanian".',
          },
        },
        required => ['interval_name'],
      },
    },
  };
}

# call_lookup_age($db, \%args) -> hashref to send back to the model as the tool's
# result. $args is the tool call's decoded arguments (expects interval_name).
# Never dies on a missing/bad/hallucinated name -- a miss is just a clean,
# explicit non-match, not an error the caller has to catch.
sub call_lookup_age {
  my ($db, $args) = @_;
  my $name = $args->{interval_name};
  return { found => 0, error => 'no interval_name given' }
    unless defined $name && length $name;
  my $row = $db->lookup_age($name);
  return { found => 0, error => "no match found for interval '$name'" } unless $row;
  return { found => 1, %$row };
}

# register_on($ollama, $db) -- wires lookup_age into a StratOllama client: registers
# the dispatch handler and returns the tool_schema list to pass as that chat's
# `tools`. The one call a caller needs to get a working lookup_age tool.
sub register_on {
  my ($ollama, $db) = @_;
  $ollama->register_tool('lookup_age', sub { call_lookup_age($db, $_[0]) });
  return [ tool_schema() ];
}

1;
