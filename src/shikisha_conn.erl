-module(shikisha_conn).

-export([start_link/1, version/0]).
-export([init/1]).

-type id() :: shikisha_session:id().
-type request() ::
    {hello, pos_integer()}
    | sessions
    | status
    | {log, id()}
    | {start, shikisha_fleet:opts()}
    | {send, id(), binary()}
    | {allow, id()}
    | {deny, id()}
    | {deny, id(), binary()}
    | {mode, id(), binary()}
    | {interrupt, id()}
    | {close, id()}
    | shutdown
    | {shutdown, keep | forget}.

-export_type([request/0]).

-define(VERSION, 4).

-spec start_link(gen_tcp:socket()) -> pid().
start_link(Listen) ->
    proc_lib:spawn_link(?MODULE, init, [Listen]).

-spec version() -> pos_integer().
version() ->
    ?VERSION.

-spec init(gen_tcp:socket()) -> ok.
init(Listen) ->
    case gen_tcp:accept(Listen) of
        {ok, Socket} ->
            ok = gen_server:cast(shikisha_server, {accepted, self()}),
            serve(Socket);
        {error, closed} ->
            ok;
        {error, Reason} ->
            exit({accept, Reason})
    end.

serve(Socket) ->
    ok = inet:setopts(Socket, [{active, once}]),
    receive
        {tcp, Socket, Frame} -> push(Socket, {reply, handle(decode(Frame))});
        {shikisha, Id, Event} -> push(Socket, {event, Id, Event});
        {tcp_closed, Socket} -> ok;
        {tcp_error, Socket, _Reason} -> ok
    end.

push(Socket, Term) ->
    case gen_tcp:send(Socket, term_to_binary(Term)) of
        ok -> serve(Socket);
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
        now => erlang:monotonic_time(second)
    };
handle({log, Id}) when is_integer(Id) ->
    shikisha:styled(Id);
handle({start, Opts}) when is_map(Opts) ->
    shikisha:start_session(maps:with([cwd, prompt, model, mode], Opts));
handle({send, Id, Text}) when is_integer(Id) ->
    shikisha:send(Id, Text);
handle({allow, Id}) when is_integer(Id) ->
    shikisha:allow(Id);
handle({deny, Id}) when is_integer(Id) ->
    shikisha:deny(Id);
handle({deny, Id, Message}) when is_integer(Id) ->
    shikisha:deny(Id, Message);
handle({mode, Id, Mode}) when is_integer(Id) ->
    shikisha:mode(Id, Mode);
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
handle(_Request) ->
    {error, unsupported}.
