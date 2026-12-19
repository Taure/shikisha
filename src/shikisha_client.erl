-module(shikisha_client).
-behaviour(gen_server).

-export([connect/1, attach/1, call/2, watch/1, close/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-spec connect(file:filename_all()) -> {ok, pid()} | {error, term()}.
connect(Path) ->
    case gen_server:start_link(?MODULE, Path, []) of
        {ok, Client} -> {ok, Client};
        {error, Reason} -> {error, Reason};
        ignore -> {error, ignore}
    end.

-spec attach(file:filename_all()) -> {ok, pid()} | {error, term()}.
attach(Path) ->
    maybe
        {ok, Client} ?= connect(Path),
        case call(Client, {hello, shikisha_conn:version()}) of
            ok ->
                {ok, Client};
            {error, Reason} ->
                ok = close(Client),
                {error, Reason}
        end
    end.

-spec call(pid(), shikisha_conn:request()) -> term().
call(Client, Request) ->
    try
        gen_server:call(Client, {call, Request}, infinity)
    catch
        exit:_ -> {error, disconnected}
    end.

-spec watch(pid()) -> ok | {error, disconnected}.
watch(Client) ->
    try
        ok = gen_server:call(Client, watch)
    catch
        exit:_ -> {error, disconnected}
    end.

-spec close(pid()) -> ok.
close(Client) ->
    try
        gen_server:stop(Client)
    catch
        exit:_ -> ok
    end.

init(Path) ->
    Options = [binary, {packet, 4}, {active, true}],
    maybe
        ok ?= shikisha_server:guarded(filename:dirname(Path)),
        {ok, Socket} ?= gen_tcp:connect({local, Path}, 0, Options, 2000),
        {ok, #{socket => Socket, waiting => queue:new(), watcher => undefined}}
    end.

handle_call({call, Request}, From, #{socket := Socket, waiting := Waiting} = State) ->
    case gen_tcp:send(Socket, term_to_binary(Request)) of
        ok -> {noreply, State#{waiting := queue:in(From, Waiting)}};
        {error, _} -> {stop, normal, {error, disconnected}, State}
    end;
handle_call(watch, {Pid, _Tag}, State) ->
    {reply, ok, State#{watcher := Pid}}.

handle_cast(_Request, State) ->
    {noreply, State}.

%% Not decoded with `safe`: replies carry atoms from daemon modules that this
%% node may not have loaded yet, and the daemon is the user's own process.
handle_info({tcp, Socket, Frame}, #{socket := Socket} = State) ->
    {noreply, received(binary_to_term(Frame), State)};
handle_info({tcp_closed, Socket}, #{socket := Socket} = State) ->
    {stop, normal, State};
handle_info({tcp_error, Socket, _Reason}, #{socket := Socket} = State) ->
    {stop, normal, State};
handle_info(_Info, State) ->
    {noreply, State}.

received({reply, Reply}, #{waiting := Waiting} = State) ->
    {{value, From}, Rest} = queue:out(Waiting),
    gen_server:reply(From, Reply),
    State#{waiting := Rest};
received({event, Id, Event}, #{watcher := Watcher} = State) when is_pid(Watcher) ->
    Watcher ! {shikisha, Id, Event},
    State;
received(_Other, State) ->
    State.
