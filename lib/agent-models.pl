# agent-models.pl DIR TICKET QA_REGEX: which models worked on a ticket, as {"implementer":[..],"qa":[..]}.
# DIR is Claude Code's log directory for the project (<config dir>/projects/<project>). A log counts by
# its agent's spawn prompt: the implementer's has "Ticket: TICKET", a QA agent's matches QA_REGEX.
# The log format is Claude Code's own and may change: anything unreadable is skipped, never an error.
use strict; use warnings; use JSON::PP;
my ($dir, $ticket, $qa) = @ARGV;
my %m = (implementer => {}, qa => {});
for my $f (glob "'$dir'/*/subagents/*.jsonl") {
  open my $h, '<', $f or next;
  my $first = <$h> // next;
  my $role = $first =~ /Ticket: \Q$ticket\E(?![\w-])/ ? 'implementer' : length $qa && $first =~ /$qa/ ? 'qa' : next;
  while (<$h>) {
    next unless /"model"/;
    my $d = eval { decode_json($_) } or next;
    my $v = ref $d->{message} eq 'HASH' ? $d->{message}{model} : undef;
    $m{$role}{$v} = 1 if defined $v && $v =~ /^[\w.:\/\@-]+$/;   # not "<synthetic>"
  }
}
print JSON::PP->new->canonical->encode({ map { $_ => [sort keys %{ $m{$_} }] } keys %m }), "\n";
