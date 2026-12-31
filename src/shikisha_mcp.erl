-module(shikisha_mcp).

-export([servers/2, serve/2, server/0, flow/0, run/1, ask/1, mine/1, place/1]).
-export([session/1, text/2, lines/2]).

-define(ANSWER_MS, 10000).
-define(TOOLS, [
    shikisha_mcp_sessions,
    shikisha_mcp_flows,
    shikisha_mcp_request,
    shikisha_mcp_log,
    shikisha_mcp_file,
    shikisha_mcp_open,
    shikisha_mcp_send,
    shikisha_mcp_title,
    shikisha_mcp_close,
    shikisha_mcp_notes,
    shikisha_mcp_remember,
    shikisha_mcp_forget
]).

%% The MCP servers a conductor starts: the operator's configured servers for
%% an agent that speaks the Agent Client Protocol, then this escript with
%% `mcp` and the flow, on the daemon's own socket. None for any other session.
%% Configured servers do not depend on the escript or the socket.
-spec servers(shikisha_flow:id() | none, shikisha_driver:agent()) -> [shikisha_driver:mcp()].
servers(none, _Agent) ->
    [];
servers(Flow, Agent) when is_integer(Flow) ->
    configured(Agent) ++ own(Flow).

configured(Agent) ->
    case lists:member(Agent, acp_agents()) of
        true ->
            [
                Server
             || Candidate <- stored(), {ok, Server} <- [shikisha_config:mcp_entry(Candidate)]
            ];
        false ->
            []
    end.

acp_agents() ->
    [Agent || Agent <- shikisha_driver:agents(), shikisha_driver:module(Agent) =:= shikisha_acp].

-spec stored() -> [term()].
stored() ->
    case application:get_env(shikisha, mcp_servers) of
        {ok, List} when is_list(List) ->
            case proper(List) of
                true -> List;
                false -> []
            end;
        _ ->
            []
    end.

proper([]) ->
    true;
proper([_ | Rest]) ->
    proper(Rest);
proper(_) ->
    false.

own(Flow) ->
    case {path(escript), path(socket)} of
        {{ok, Escript}, {ok, Socket}} ->
            [
                #{
                    name => ~"shikisha",
                    command => Escript,
                    args => [~"mcp", integer_to_binary(Flow)],
                    env => [{~"SHIKISHA_SOCKET", Socket}]
                }
            ];
        _ ->
            []
    end.

path(Key) ->
    case application:get_env(shikisha, Key) of
        {ok, Path} when is_binary(Path) ->
            {ok, Path};
        {ok, Path} when is_list(Path) ->
            case unicode:characters_to_binary([Char || Char <- Path, is_integer(Char)]) of
                Bytes when is_binary(Bytes) -> {ok, Bytes};
                _ -> error
            end;
        _ ->
            error
    end.

%% Reads MCP requests on stdin until it closes. Nothing but MCP may reach
%% stdout, so the logger is off.
-spec serve(shikisha_flow:id(), file:filename_all()) -> ok.
serve(Flow, Socket) ->
    ok = logger:set_primary_config(level, none),
    ok = io:setopts(standard_io, [{encoding, unicode}]),
    _ = application:load(shikisha),
    ok = application:set_env(shikisha, mcp, #{flow => Flow, socket => Socket}),
    madoguchi_stdio:start(server()).

-spec server() -> madoguchi:server().
server() ->
    #{name => ~"shikisha", version => version(), tools => ?TOOLS}.

version() ->
    case application:get_key(shikisha, vsn) of
        {ok, Vsn} when is_list(Vsn) ->
            list_to_binary([Char || Char <- Vsn, is_integer(Char), Char < 128]);
        _ ->
            ~"0"
    end.

-spec flow() -> shikisha_flow:id().
flow() ->
    case application:get_env(shikisha, mcp) of
        {ok, #{flow := Flow}} when is_integer(Flow) -> Flow
    end.

%% A command of `shikisha_cli`, as a script runs it, and what it prints.
-spec run(shikisha_cli:command()) -> {ok, binary()} | {error, binary()}.
run(Command) ->
    case shikisha_cli:reply(Command, ask(shikisha_cli:request(Command))) of
        {ok, Output} -> {ok, iolist_to_binary(Output)};
        {error, Message} -> {error, Message}
    end.

%% One request over the socket, from a process of its own that the client
%% is linked to: a daemon that does not answer takes only that process.
-spec ask(shikisha_conn:request()) -> term().
ask(Request) ->
    {ok, #{socket := Socket}} = application:get_env(shikisha, mcp),
    true = is_list(Socket) orelse is_binary(Socket),
    Self = self(),
    {Pid, Ref} = spawn_monitor(fun() -> Self ! {self(), asked(Socket, Request)} end),
    receive
        {Pid, Reply} ->
            erlang:demonitor(Ref, [flush]),
            Reply;
        {'DOWN', Ref, process, Pid, _} ->
            {error, disconnected}
    after ?ANSWER_MS ->
        exit(Pid, kill),
        receive
            {'DOWN', Ref, process, Pid, _} -> {error, disconnected}
        end
    end.

asked(Socket, Request) ->
    case shikisha_client:attach(Socket) of
        {ok, Client} ->
            try
                shikisha_client:call(Client, Request)
            after
                shikisha_client:close(Client)
            end;
        {error, _} ->
            {error, no_daemon}
    end.

%% Whether this conductor opened session `Id`: only those it may send to,
%% retitle or close.
-spec mine(shikisha_session:id()) -> ok | {error, binary()}.
mine(Id) ->
    Flow = flow(),
    case ask(sessions) of
        Sessions when is_list(Sessions) ->
            case
                [
                    Owner
                 || #{id := Other} = Info <- Sessions,
                    Other =:= Id,
                    Owner <- [maps:get(owner, Info, none)]
                ]
            of
                [Flow] -> ok;
                [_] -> {error, shikisha_screen:reason(not_owned)};
                [] -> {error, shikisha_screen:reason(not_found)}
            end;
        _ ->
            {error, ~"the daemon could not be reached"}
    end.

%% A directory the conductor names: at or under its own, read lexically.
-spec place(binary()) -> {ok, binary()} | {error, binary()}.
place(Dir) ->
    Flow = flow(),
    case ask(flows) of
        Flows when is_list(Flows) ->
            case [Cwd || #{id := Other, cwd := Cwd} <- Flows, Other =:= Flow, is_binary(Cwd)] of
                [Cwd] ->
                    case shikisha_flow_git:place(Cwd, Dir) of
                        {ok, Placed} -> {ok, Placed};
                        {error, Reason} -> {error, shikisha_screen:reason(Reason)}
                    end;
                [] ->
                    {error, ~"this conductor's flow is gone"}
            end;
        _ ->
            {error, ~"the daemon could not be reached"}
    end.

%% The session id in the arguments of a tool.
-spec session(map()) -> {ok, shikisha_session:id()} | {error, binary()}.
session(#{~"session" := Id}) when is_integer(Id), Id > 0 -> {ok, Id};
session(_Arguments) -> {error, ~"session must be a session id"}.

%% A text argument that is not empty.
-spec text(binary(), map()) -> {ok, binary()} | {error, binary()}.
text(Name, Arguments) ->
    case maps:get(Name, Arguments, none) of
        Text when is_binary(Text), Text =/= <<>> -> {ok, Text};
        _ -> {error, <<Name/binary, " must be text">>}
    end.

%% A header line and the lines a script reads, for an agent to read.
-spec lines([binary(), ...], binary()) -> binary().
lines(Header, Rows) ->
    iolist_to_binary([tabbed(Header), $\n, Rows]).

tabbed([Field]) -> [Field];
tabbed([Field | Fields]) -> [Field, $\t | tabbed(Fields)].
