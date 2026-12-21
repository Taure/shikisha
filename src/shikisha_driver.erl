-module(shikisha_driver).

%% What a session needs from the CLI it runs: how to start it, what its
%% output lines mean and what to write to it. A session owns the port and
%% the state machine; a driver is the wire format and nothing else, so it
%% never opens a port, sends a message or reads the clock for a decision.
%%
%% Every callback that makes output answers the lines to write and its own
%% state, which the session keeps and hands back.

-export([module/1, agents/0]).

-type agent() :: claude.
-type state() :: term().
-type start() :: #{
    cwd := binary(),
    session_id := binary() | undefined,
    model := binary(),
    mode := binary() | undefined,
    args := [string()]
}.

-export_type([agent/0, state/0, start/0]).

%% The modes an operator may pick. A mode that skips every permission
%% request has no place in this list.
-callback modes() -> [binary()].
%% The arguments after the configured command. With a `session_id` they
%% resume that session.
-callback args(start()) -> [string()].
%% Called when the port is open, before any line is read.
-callback open(start()) -> {iodata(), state()}.
-callback decode(binary(), state()) -> {shikisha_proto:event(), iodata(), state()}.
-callback user(binary(), state()) -> {iodata(), state()}.
-callback allow(shikisha_proto:permission(), state()) -> {iodata(), state()}.
-callback deny(shikisha_proto:permission(), binary(), state()) -> {iodata(), state()}.
-callback interrupt(state()) -> {iodata(), state()}.
-callback mode(binary(), state()) -> {iodata(), state()}.

%% The set is closed: a name from outside is matched here, never applied.
-spec agents() -> [agent()].
agents() ->
    [claude].

-spec module(agent()) -> module().
module(claude) -> shikisha_claude.
