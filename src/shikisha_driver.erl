-module(shikisha_driver).

%% What a session needs from the CLI it runs: how to start it, what its
%% output lines mean and what to write to it. A session owns the port and
%% the state machine; a driver is the wire format and nothing else, so it
%% never opens a port, sends a message or reads the clock for a decision.
%%
%% Every callback that makes output answers the lines to write and its own
%% state, which the session keeps and hands back.
%%
%% A driver may write without being asked: a handshake, the next prompt, a
%% refusal of something the CLI wants. It never grants a request for
%% permission by itself. That is written only in `allow/2`, which the session
%% calls for the request an operator named.

-export([
    module/1, modules/0, agents/0, agent/1, modes/1, models/1, model/2, listed/1, named/1, command/1
]).

-type agent() :: claude | opencode | vibe | pi.
-type state() :: term().
-type start() :: #{
    cwd := binary(),
    session_id := binary() | undefined,
    model := binary(),
    mode := binary() | undefined,
    args := [string()],
    mcp => [mcp()],
    box => shikisha_sandbox:box() | none
}.
%% An MCP server the agent is to start for this session, over stdio.
-type mcp() :: #{
    name := binary(),
    command := binary(),
    args := [binary()],
    env := [{binary(), binary()}]
}.

%% The events to act on in their order, the lines to write, the state.
-type step() :: {[shikisha_proto:event()], iodata(), state()}.

-export_type([agent/0, state/0, start/0, mcp/0, step/0]).

%% The modes an operator may pick for a session of that agent, the one a new
%% session starts in first. A mode that answers permission requests by
%% itself has no place in this list.
-callback modes(agent()) -> [binary()].
%% Whether the mode a session asks for after a restart is the one the CLI
%% reported last. Where it is not, it is the one the operator picked, whatever
%% mode the CLI opened in or moved itself to.
-callback follows() -> boolean().
%% The arguments after the configured command. With a `session_id` they
%% resume that session.
-callback args(start()) -> [string()].
%% Whether what the CLI writes to stderr is read with its output, as lines
%% that are no events, or is left apart. Two writers on one pipe can cut a
%% long line of each other in two.
-callback stderr() -> mixed | apart.
%% Called when the port is open, before any line is read.
-callback open(start()) -> {iodata(), state()}.
%% One line of output. It can stand for no event or for several.
-callback decode(binary(), state()) -> step().
-callback user(binary(), state()) -> {iodata(), state()}.
-callback allow(shikisha_proto:permission(), state()) -> {iodata(), state()}.
-callback deny(shikisha_proto:permission(), binary(), state()) -> {iodata(), state()}.
%% The events are for what the interrupt settles at once, such as a request
%% that is no longer open.
-callback interrupt(state()) -> step().
-callback mode(binary(), state()) -> {iodata(), state()}.
%% The state of a build before this one, in the shape of this one.
-callback code_change(state()) -> state().

%% The set is closed: a name from outside is matched here, never applied.
-spec agents() -> [agent()].
agents() ->
    [claude, opencode, vibe, pi].

-spec module(agent()) -> module().
module(claude) -> shikisha_claude;
module(opencode) -> shikisha_acp;
module(vibe) -> shikisha_acp;
module(pi) -> shikisha_pi.

%% The agent a name stands for, as a peer or the sessions file gives it.
-spec agent(term()) -> {ok, agent()} | error.
agent(Name) ->
    case [Agent || Agent <- agents(), Name =:= Agent orelse Name =:= atom_to_binary(Agent)] of
        [Agent] -> {ok, Agent};
        [] -> error
    end.

%% The modes an operator may pick for a session of that agent, none for a
%% name that is no agent.
-spec modes(term()) -> [binary()].
modes(Name) ->
    case agent(Name) of
        {ok, Agent} -> (module(Agent)):modes(Agent);
        error -> []
    end.

%% The models a session of that agent may be given. Claude takes the name
%% as an argument and the store checks it; an agent of `shikisha_acp` and
%% pi can switch to models served outside the providers the operator chose,
%% so they get only those listed in `models` in the app env, none by default.
-spec models(agent()) -> any | [binary()].
models(claude) ->
    any;
models(Agent) ->
    case application:get_env(shikisha, models) of
        {ok, #{Agent := Models}} when is_list(Models) ->
            [Model || Model <- Models, is_binary(Model)];
        _ ->
            []
    end.

%% The model as given when the agent may have it, else none: the agent's own.
-spec model(agent(), term()) -> binary().
model(Agent, Model) when is_binary(Model) ->
    case models(Agent) of
        any -> Model;
        Models -> picked(lists:member(Model, Models), Model)
    end;
model(_Agent, _Model) ->
    ~"".

picked(true, Model) -> Model;
picked(false, _Model) -> ~"".

%% The models of a list as an operator writes it in the environment,
%% separated by commas or blanks. A name that could read as a flag, or is
%% not one word of text, is left out.
-spec listed(string()) -> [binary()].
listed(Text) ->
    case unicode:characters_to_binary(Text) of
        Given when is_binary(Given) ->
            [
                Model
             || Model <- binary:split(Given, [~",", ~" ", ~"\t", ~"\n"], [global, trim_all]),
                named(Model)
            ];
        _ ->
            []
    end.

%% A model name that cannot read as a flag and is one word of text.
-spec named(binary()) -> boolean().
named(<<"-", _/binary>>) ->
    false;
named(Model) ->
    byte_size(Model) =< 256 andalso shikisha_proto:valid(Model) andalso
        nomatch =:= re:run(Model, ~"[[:space:][:cntrl:]]", [unicode]).

%% What starts the agent when nothing else is configured.
-spec command(agent()) -> [string()].
command(claude) -> ["claude"];
command(opencode) -> ["opencode", "acp"];
command(vibe) -> ["vibe-acp"];
command(pi) -> ["pi"].

%% The module of every agent, each once.
-spec modules() -> [module()].
modules() ->
    [shikisha_claude, shikisha_acp, shikisha_pi].
