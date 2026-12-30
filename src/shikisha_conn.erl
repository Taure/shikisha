-module(shikisha_conn).

-export([start_link/1, version/0]).
-export([init/1, serve/1]).

-type id() :: shikisha_session:id().
-type request() ::
    {hello, pos_integer()}
    | sessions
    | status
    | {log, id()}
    | {log, id(), non_neg_integer()}
    | {start, shikisha_fleet:opts()}
    | {send, id(), binary()}
    | {allow, id(), binary()}
    | {answer, id(), binary(), map()}
    | {deny, id(), binary()}
    | {deny, id(), binary(), binary()}
    | {mode, id(), binary()}
    | {title, id(), binary()}
    | {wait, id()}
    | {renew, id()}
    | {fresh, id()}
    | {interrupt, id()}
    | {close, id()}
    | shutdown
    | {shutdown, keep | forget}
    | reload
    | {flow, map()}
    | flows
    | {flow_wait, shikisha_flow:id()}
    | {decide, shikisha_flow:id(), shikisha_flow:decision()}
    | {build, shikisha_flow:id()}
    | {flow_file, shikisha_flow:id(), binary()}
    | notes
    | {remember, binary()}
    | {forget, pos_integer()}.

-export_type([request/0]).

-define(VERSION, 34).
%% A console asks for its status every second; a flow busy with a step for
%% longer is left out of that one.
-define(FLOW_MS, 500).
-define(TURN_MS, 5000).

-spec start_link(gen_tcp:socket()) -> pid().
start_link(Listen) ->
    proc_lib:spawn_link(?MODULE, init, [Listen]).

-spec version() -> pos_integer().
version() ->
    ?VERSION.

%% `init/1` and `serve/1` call themselves by their full name, and at least
%% every ?TURN_MS, so that a connection leaves the code a reload replaced.
-spec init(gen_tcp:socket()) -> ok.
init(Listen) ->
    case gen_tcp:accept(Listen, ?TURN_MS) of
        {ok, Socket} ->
            ok = gen_server:cast(shikisha_server, {accepted, self()}),
            ?MODULE:serve(Socket);
        {error, timeout} ->
            ?MODULE:init(Listen);
        {error, closed} ->
            ok;
        {error, Reason} ->
            exit({accept, Reason})
    end.

-spec serve(gen_tcp:socket()) -> ok.
serve(Socket) ->
    %% A socket that closed while this loop came round cannot be set, and
    %% then there is nobody left to serve.
    case inet:setopts(Socket, [{active, once}]) of
        ok ->
            receive
                {tcp, Socket, Frame} -> replied(Socket, handle(decode(Frame)));
                {shikisha, Id, changed} -> push(Socket, {event, Id, settled(Id)}, waited(Id));
                {shikisha, Id, Event} -> push(Socket, {event, Id, Event}, waited(Id));
                {shikisha_flow, Id, changed} -> flow_waited(Socket, Id);
                {tcp_closed, Socket} -> ok;
                {tcp_error, Socket, _Reason} -> ok
            after ?TURN_MS -> ?MODULE:serve(Socket)
            end;
        {error, _} ->
            ok
    end.

%% A session says it changed for every line its CLI writes, and a console
%% only needs to know that it did since it last asked. What is already
%% waiting for the same session goes out as one event.
settled(Id) ->
    receive
        {shikisha, Id, changed} -> settled(Id)
    after 0 -> changed
    end.

%% A `wait` is answered when the session waits on the operator, which may
%% be at once or at one of its later events. The connection goes on serving
%% meanwhile and holds the id it waits for.
replied(Socket, {waiting, Id}) ->
    _ = put(waiting, Id),
    ?MODULE:serve(Socket);
replied(Socket, Reply) ->
    push(Socket, {reply, Reply}).

waited(Id) ->
    case get(waiting) of
        Id ->
            case waits(Id) of
                {waiting, Id} ->
                    none;
                Reply ->
                    _ = erase(waiting),
                    {reply, Reply}
            end;
        _ ->
            none
    end.

waits(Id) ->
    case shikisha:info(Id) of
        #{state := State} when State =:= working -> {waiting, Id};
        #{state := State} -> {ok, State};
        {error, Reason} -> {error, Reason}
    end.

%% A flow says it changed when it moves on. A `flow wait` is answered once
%% the flow waits on the operator or has ended.
flow_waited(Socket, Id) ->
    case get(waiting) of
        {flow, Id} ->
            case flow_waits(Id) of
                {waiting, _} ->
                    ?MODULE:serve(Socket);
                Reply ->
                    _ = erase(waiting),
                    push(Socket, {reply, Reply})
            end;
        _ ->
            ?MODULE:serve(Socket)
    end.

flow_waits(Id) ->
    case shikisha:flow(Id) of
        #{state := State} when
            State =:= at_gate; State =:= done; State =:= rejected; State =:= failed
        ->
            {ok, State};
        #{state := _Working} ->
            {waiting, {flow, Id}};
        {error, Reason} ->
            {error, Reason}
    end.

push(Socket, Term) ->
    case gen_tcp:send(Socket, term_to_binary(Term)) of
        ok -> ?MODULE:serve(Socket);
        {error, _} -> ok
    end.

push(Socket, Term, none) ->
    push(Socket, Term);
push(Socket, Term, Reply) ->
    case gen_tcp:send(Socket, term_to_binary(Term)) of
        ok -> push(Socket, Reply);
        {error, _} -> ok
    end.

decode(<<131, 80, _/binary>>) ->
    unsupported;
decode(Frame) ->
    try
        binary_to_term(Frame, [safe])
    catch
        error:badarg -> unsupported
    end.

handle({hello, ?VERSION}) ->
    maybe
        ok ?= shikisha_server:attach(),
        pg:join(shikisha, watchers, self())
    end;
handle({hello, _Other}) ->
    {error, {version, ?VERSION}};
handle(sessions) ->
    shikisha:sessions();
handle(status) ->
    #{
        sessions => shikisha:sessions(),
        free_mb => shikisha_admission:free_mb(),
        now => erlang:monotonic_time(second),
        flows => shikisha_flows:list(?FLOW_MS)
    };
handle({log, Id}) when is_integer(Id) ->
    shikisha:styled(Id);
handle({log, Id, Since}) when is_integer(Id), is_integer(Since), Since >= 0 ->
    shikisha:styled(Id, Since);
handle({start, Opts}) when is_map(Opts) ->
    shikisha:start_session(maps:with([agent, cwd, prompt, model, mode, owner], Opts));
handle({send, Id, Text}) when is_integer(Id) ->
    shikisha:send(Id, Text);
handle({allow, Id, Request}) when is_integer(Id), is_binary(Request) ->
    shikisha:allow(Id, Request);
handle({answer, Id, Request, Answers}) when is_integer(Id), is_binary(Request), is_map(Answers) ->
    shikisha:answers(Id, Request, Answers);
handle({deny, Id, Request}) when is_integer(Id), is_binary(Request) ->
    shikisha:deny(Id, Request);
handle({deny, Id, Request, Message}) when is_integer(Id), is_binary(Request) ->
    shikisha:deny(Id, Request, Message);
handle({mode, Id, Mode}) when is_integer(Id) ->
    shikisha:mode(Id, Mode);
handle({title, Id, Text}) when is_integer(Id) ->
    shikisha:title(Id, Text);
handle({wait, Id}) when is_integer(Id) ->
    waits(Id);
handle({renew, Id}) when is_integer(Id) ->
    shikisha:renew(Id);
handle({fresh, Id}) when is_integer(Id) ->
    shikisha:fresh(Id);
handle({interrupt, Id}) when is_integer(Id) ->
    shikisha:interrupt(Id);
handle({close, Id}) when is_integer(Id) ->
    shikisha:stop_session(Id);
%% The bare request is the one a console from before saved sessions sends,
%% and that console then says every session is closed. So they are.
handle(shutdown) ->
    _ = shikisha_server:shutdown(forget),
    ok;
handle({shutdown, keep}) ->
    {ok, #{saved => shikisha_server:shutdown(keep)}};
handle({shutdown, forget}) ->
    _ = shikisha_server:shutdown(forget),
    ok;
handle({flow, Opts}) when is_map(Opts) ->
    shikisha:start_flow(maps:with([kind, cwd, task, plan, from, author, reviewer, size], Opts));
handle(flows) ->
    shikisha:flows();
handle({flow_wait, Id}) when is_integer(Id) ->
    flow_waits(Id);
handle({flow_file, Id, Name}) when is_integer(Id), is_binary(Name) ->
    shikisha:flow_file(Id, Name);
handle(notes) ->
    shikisha_notes:list();
handle({remember, Text}) when is_binary(Text) ->
    shikisha_notes:remember(Text);
handle({forget, N}) when is_integer(N), N > 0 ->
    shikisha_notes:forget(N);
handle({decide, Id, approve}) when is_integer(Id) ->
    shikisha:decide(Id, approve);
handle({decide, Id, merge}) when is_integer(Id) ->
    shikisha:decide(Id, merge);
handle({decide, Id, hold}) when is_integer(Id) ->
    shikisha:decide(Id, hold);
handle({decide, Id, {How, Text}}) when
    is_integer(Id), (How =:= reject orelse How =:= back), is_binary(Text)
->
    shikisha:decide(Id, {How, Text});
handle({decide, Id, {size, Size}}) when is_integer(Id), is_atom(Size) ->
    shikisha:decide(Id, {size, Size});
handle({build, Id}) when is_integer(Id) ->
    shikisha:build(Id);
handle(reload) ->
    reloaded(shikisha_reload:run());
handle(_Request) ->
    {error, unsupported}.

%% This clause is the code from before the reload, `?MODULE:version/0` the code
%% after it. A console that attached to the old protocol cannot stay.
reloaded({ok, Modules}) ->
    Detached = ?MODULE:version() =/= ?VERSION,
    _ = Detached andalso shikisha_server:detach(),
    {ok, #{loaded => Modules, detached => Detached, path => shikisha_reload:path()}};
reloaded({error, Reason}) ->
    {error, Reason}.
