-module(shikisha_claude).
-behaviour(shikisha_driver).

%% `claude -p` speaking stream-json in both directions. The wire format
%% itself is `shikisha_proto`.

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

-define(FLAGS, [
    "-p",
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--verbose",
    "--permission-prompt-tool",
    "stdio"
]).

-spec modes(shikisha_driver:agent()) -> [binary()].
modes(_Agent) ->
    shikisha_proto:modes().

%% `claude` is started in the mode asked for and changes it for a reason the
%% operator saw, such as a plan they accepted.
-spec follows() -> true.
follows() ->
    true.

-spec args(shikisha_driver:start()) -> [string()].
args(#{session_id := Session, args := Args} = Start) when is_binary(Session) ->
    ?FLAGS ++ ["--resume", binary_to_list(Session) | wanted(Start) ++ Args];
args(#{model := ~"", args := Args} = Start) ->
    ?FLAGS ++ wanted(Start) ++ Args;
args(#{model := Model, args := Args} = Start) ->
    ?FLAGS ++ ["--model", binary_to_list(Model) | wanted(Start) ++ Args].

wanted(#{mode := undefined}) -> [];
wanted(#{mode := Mode}) -> ["--permission-mode", binary_to_list(Mode)].

%% A line of `claude` that is no JSON is shown as it is.
-spec stderr() -> mixed.
stderr() ->
    mixed.

%% Nothing to say first, and nothing to remember between lines.
-spec open(shikisha_driver:start()) -> {iodata(), shikisha_driver:state()}.
open(_Start) ->
    {[], none}.

-spec decode(binary(), shikisha_driver:state()) -> shikisha_driver:step().
decode(Line, State) ->
    {[shikisha_proto:decode(Line)], [], State}.

-spec user(binary(), shikisha_driver:state()) -> {iodata(), shikisha_driver:state()}.
user(Text, State) ->
    {shikisha_proto:user(Text), State}.

-spec allow(shikisha_proto:permission(), shikisha_driver:state()) ->
    {iodata(), shikisha_driver:state()}.
allow(Request, State) ->
    {shikisha_proto:allow(Request), State}.

-spec deny(shikisha_proto:permission(), binary(), shikisha_driver:state()) ->
    {iodata(), shikisha_driver:state()}.
deny(Request, Message, State) ->
    {shikisha_proto:deny(Request, Message), State}.

-spec interrupt(shikisha_driver:state()) -> shikisha_driver:step().
interrupt(State) ->
    {[], shikisha_proto:interrupt(request_id()), State}.

-spec mode(binary(), shikisha_driver:state()) -> {iodata(), shikisha_driver:state()}.
mode(Mode, State) ->
    {shikisha_proto:mode(request_id(), Mode), State}.

-spec code_change(shikisha_driver:state()) -> shikisha_driver:state().
code_change(State) ->
    State.

request_id() ->
    integer_to_binary(erlang:unique_integer([positive])).
