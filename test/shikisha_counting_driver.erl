-module(shikisha_counting_driver).
-behaviour(shikisha_driver).

%% `shikisha_claude` with a state of its own: it counts the lines it read,
%% and at the first result it says so in the log and writes a prompt nobody
%% asked it for. A session that drops what a driver answers fails with it.

-export([
    modes/1,
    follows/0,
    args/1,
    stderr/0,
    open/1,
    decode/2,
    user/2,
    allow/2,
    deny/3,
    interrupt/1,
    mode/2
]).
-export([code_change/1]).

modes(Agent) -> shikisha_claude:modes(Agent).
follows() -> true.
args(Start) -> shikisha_claude:args(Start).
stderr() -> mixed.
open(_Start) -> {[], 0}.

decode(Line, Count) ->
    case shikisha_claude:decode(Line, none) of
        {[{result, _} = Result], [], none} when Count < 100 ->
            Seen = {log, [[{[], ~"the driver read a result"}]]},
            {[Seen, Result], shikisha_proto:user(~"from the driver"), Count + 101};
        {Events, [], none} ->
            {Events, [], Count + 1}
    end.

user(Text, Count) -> {shikisha_proto:user(Text), Count}.
allow(Request, Count) -> {shikisha_proto:allow(Request), Count}.
deny(Request, Message, Count) -> {shikisha_proto:deny(Request, Message), Count}.

%% An interrupt settles the oldest request of the fake, as a driver whose
%% protocol has no answer to wait for would.
interrupt(Count) ->
    {[], Out, none} = shikisha_claude:interrupt(none),
    {[{cancel, ~"req-a"}], Out, Count}.

mode(Mode, Count) ->
    {Out, none} = shikisha_claude:mode(Mode, none),
    {Out, Count}.

code_change(Count) -> Count.
