-module(shikisha_server).
-behaviour(gen_server).

-include_lib("kernel/include/logger.hrl").
-include_lib("kernel/include/file.hrl").

-export([
    start_link/1,
    attach/0,
    detach/0,
    shutdown/1,
    wait/0, wait/1,
    guarded/1,
    private/1,
    owned/2,
    me/0
]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(IDLE_MS, 30000).
-define(WAIT_MS, 1000).
-define(FRAME_MAX, 1 bsl 20).
-define(TYPE_BITS, 8#170000).
-define(SOCKET_BITS, 8#140000).

-spec start_link(file:filename_all()) -> gen_server:start_ret().
start_link(Path) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Path, []).

-spec attach() -> ok | {error, stopping}.
attach() ->
    case gen_server:call(?MODULE, attach) of
        ok -> ok;
        {error, stopping} -> {error, stopping}
    end.

%% With `keep` the sessions stay saved for the next daemon, with `forget`
%% they are closed for good.
%% Answers how many sessions are saved for the next daemon.
-spec shutdown(keep | forget) -> non_neg_integer().
shutdown(How) ->
    case gen_server:call(?MODULE, {shutdown, How}, infinity) of
        Kept when is_integer(Kept), Kept >= 0 -> Kept
    end.

%% Closes the connection of every attached console.
-spec detach() -> ok.
detach() ->
    ok = gen_server:call(?MODULE, detach).

-spec wait() -> ok.
wait() ->
    case wait(?WAIT_MS) of
        ok -> ok;
        timeout -> ?MODULE:wait()
    end.

%% With a time limit for a caller that has to come back, as the daemon's main
%% process does to leave code a reload replaced.
-spec wait(timeout()) -> ok | timeout.
wait(Ms) ->
    try gen_server:call(?MODULE, wait, Ms) of
        ok -> ok
    catch
        exit:{timeout, _} ->
            timeout;
        exit:_ ->
            timer:sleep(100),
            timeout
    end.

-spec guarded(file:filename_all()) -> ok | {error, term()}.
guarded(Dir) ->
    case file:read_link_info(Dir) of
        {ok, Info} ->
            case owned(Info, me()) of
                true -> ok;
                false -> {error, {shared_directory, Dir}}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

%% A directory closed to others, and ours. The mode alone does not say so:
%% another user can close a directory of theirs and let us in by other means,
%% as an access list on macOS does, which the mode does not show.
-spec owned(file:file_info(), non_neg_integer() | undefined) -> boolean().
owned(#file_info{type = directory, mode = Mode, uid = Owner}, Me) when
    is_integer(Mode), Mode band 8#077 =:= 0
->
    Me =:= undefined orelse Owner =:= Me;
owned(#file_info{}, _Me) ->
    false.

%% The user this runs as, where there is a way to ask that needs no PATH.
-spec me() -> non_neg_integer() | undefined.
me() ->
    case os:type() of
        {unix, linux} ->
            case file:read_file_info("/proc/self") of
                {ok, #file_info{uid = Uid}} when is_integer(Uid) -> Uid;
                _ -> undefined
            end;
        {unix, darwin} ->
            case shikisha_admission:output("/usr/bin/id", ["-u"]) of
                undefined -> undefined;
                Printed -> uid(string:trim(Printed))
            end;
        _ ->
            undefined
    end.

uid(Digits) ->
    case re:run(Digits, ~B"^\d{1,10}$", [{capture, none}]) of
        match -> binary_to_integer(Digits);
        nomatch -> undefined
    end.

init(Path) ->
    process_flag(trap_exit, true),
    case listen(Path) of
        {ok, Listen} ->
            _ = erlang:send_after(?IDLE_MS, self(), idle),
            State = #{
                path => Path,
                listen => Listen,
                acceptor => undefined,
                clients => [],
                waiters => []
            },
            {ok, accept(State)};
        {error, Reason} ->
            {error, Reason}
    end.

handle_call(attach, _From, #{listen := closed} = State) ->
    {reply, {error, stopping}, State};
handle_call(attach, {Pid, _Tag}, #{clients := Clients} = State) ->
    {reply, ok, State#{clients := lists:usort([Pid | Clients])}};
handle_call({shutdown, How}, _From, State) ->
    ?LOG_NOTICE(#{msg => daemon_shutdown, sessions => How}),
    Kept = shikisha_fleet:stop_all(How),
    {reply, Kept, close(State)};
handle_call(wait, _From, #{listen := closed} = State) ->
    {reply, ok, State};
handle_call(wait, {Pid, _Tag} = From, #{waiters := Waiters} = State) ->
    Others = [Waiter || {Other, _} = Waiter <- Waiters, Other =/= Pid],
    {noreply, State#{waiters := [From | Others]}};
%% Not the caller: the connection that asked for the reload has its answer
%% still to send.
handle_call(detach, {Caller, _Tag}, #{clients := Clients} = State) ->
    _ = [exit(Pid, shutdown) || Pid <- Clients, Pid =/= Caller],
    {reply, ok, State}.

handle_cast({accepted, Pid}, #{acceptor := Pid} = State) ->
    {noreply, accept(State)};
handle_cast(_Request, State) ->
    {noreply, State}.

handle_info({'EXIT', Pid, Reason}, #{acceptor := Pid, listen := Listen} = State) when
    Listen =/= closed
->
    {stop, {acceptor, Reason}, State};
handle_info({'EXIT', Pid, _Reason}, #{clients := Clients} = State) ->
    case lists:member(Pid, Clients) of
        true -> {noreply, idle(State#{clients := lists:delete(Pid, Clients)})};
        false -> {noreply, State}
    end;
handle_info(idle, State) ->
    {noreply, idle(State)};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, State) ->
    _ = close(State),
    ok.

code_change(_Vsn, State, _Extra) ->
    {ok, State}.

listen(Path) ->
    Options = [
        binary,
        {packet, 4},
        {packet_size, ?FRAME_MAX},
        {active, false},
        {send_timeout, 5000},
        {ifaddr, {local, Path}}
    ],
    maybe
        ok ?= private(filename:dirname(Path)),
        {ok, Listen} ?= gen_tcp:listen(0, Options),
        ok ?= file:change_mode(Path, 8#600),
        {ok, Listen}
    else
        {error, eaddrinuse} -> replace(Path);
        {error, Reason} -> {error, Reason}
    end.

replace(Path) ->
    maybe
        {ok, #file_info{mode = Mode}} ?= file:read_link_info(Path),
        true ?= is_integer(Mode) andalso Mode band ?TYPE_BITS =:= ?SOCKET_BITS,
        {error, econnrefused} ?= gen_tcp:connect({local, Path}, 0, [], 1000),
        ok ?= file:delete(Path),
        listen(Path)
    else
        false ->
            {error, {not_a_socket, Path}};
        {ok, Live} ->
            ok = gen_tcp:close(Live),
            {error, already_running};
        {error, Reason} ->
            {error, Reason}
    end.

%% The directory of the socket, closed to other users. A new one is made
%% under another name and renamed: a console that finds the directory before
%% its mode is set refuses it for good.
-spec private(file:filename_all()) -> ok | {error, term()}.
private(Dir) ->
    case guarded(Dir) of
        {error, enoent} -> made(Dir, unicode:characters_to_binary([Dir, $., os:getpid()]));
        Known -> Known
    end.

made(Dir, Hidden) when is_binary(Hidden) ->
    _ = file:del_dir(Hidden),
    maybe
        ok ?= filelib:ensure_dir(Dir),
        ok ?= file:make_dir(Hidden),
        ok ?= file:change_mode(Hidden, 8#700),
        ok ?= file:rename(Hidden, Dir)
    else
        {error, Reason} ->
            _ = file:del_dir(Hidden),
            %% Another daemon may have made the directory meanwhile.
            case guarded(Dir) of
                {error, enoent} -> {error, Reason};
                Known -> Known
            end
    end;
made(Dir, _Hidden) ->
    {error, {bad_path, Dir}}.

accept(#{listen := closed} = State) ->
    State#{acceptor := undefined};
accept(#{listen := Listen} = State) ->
    State#{acceptor := shikisha_conn:start_link(Listen)}.

%% Done when no console is attached, no session runs and no flow is making
%% its worktree: such a flow opens its sessions once it has.
idle(#{listen := Listen, clients := []} = State) when Listen =/= closed ->
    case shikisha_session_sup:pids() =:= [] andalso not preparing() of
        true ->
            ?LOG_NOTICE(#{msg => daemon_idle}),
            close(State);
        false ->
            State
    end;
idle(State) ->
    State.

preparing() ->
    try shikisha_flows:list(500) of
        Flows -> [Id || #{id := Id, state := preparing} <- Flows] =/= []
    catch
        exit:_ -> false
    end.

close(#{listen := closed} = State) ->
    State;
close(#{listen := Listen, path := Path, waiters := Waiters} = State) ->
    ok = gen_tcp:close(Listen),
    _ = file:delete(Path),
    _ = [gen_server:reply(Waiter, ok) || Waiter <- Waiters],
    State#{listen := closed, waiters := []}.
