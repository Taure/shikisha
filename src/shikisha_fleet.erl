-module(shikisha_fleet).
-behaviour(gen_server).

-include_lib("kernel/include/logger.hrl").

-export([start_link/0, start/1, stop/1, stop_all/1, pid/1, pids/0, keep/1, forget/1, history/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, code_change/3]).

-type opts() :: #{
    agent => shikisha_driver:agent(),
    cwd => binary(),
    prompt => binary(),
    model => binary(),
    mode => binary(),
    args => [string()],
    owner => shikisha_flow:id(),
    conductor => shikisha_flow:id(),
    inputs => binary(),
    tokens => non_neg_integer(),
    quota => true
}.
-type refusal() ::
    shikisha_admission:refusal()
    | {not_a_directory, binary()}
    | {not_found, string()}
    | invalid_text
    | invalid_mode
    | invalid_agent.

-export_type([opts/0, refusal/0]).

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec start(opts()) -> {ok, shikisha_session:id()} | {error, refusal() | term()}.
start(Opts) ->
    case gen_server:call(?MODULE, {start, Opts}) of
        {ok, Id} when is_integer(Id) -> {ok, Id};
        {error, Reason} -> {error, Reason}
    end.

%% Closes a session for good: it is not saved for the next daemon.
-spec stop(shikisha_session:id()) -> ok | {error, not_found}.
stop(Id) ->
    case gen_server:call(?MODULE, {stop, Id}) of
        ok -> ok;
        {error, not_found} -> {error, not_found}
    end.

%% Stops every session. With `keep` they stay saved and the next daemon
%% resumes them, with `forget` nothing is left to resume.
%% Answers how many sessions are saved.
-spec stop_all(keep | forget) -> non_neg_integer().
stop_all(How) ->
    case gen_server:call(?MODULE, {stop_all, How}, infinity) of
        Kept when is_integer(Kept), Kept >= 0 -> Kept
    end.

-spec pid(shikisha_session:id()) -> {ok, pid()} | error.
pid(Id) ->
    case gen_server:call(?MODULE, {pid, Id}) of
        {ok, Pid} when is_pid(Pid) -> {ok, Pid};
        error -> error
    end.

-spec pids() -> [pid()].
pids() ->
    case gen_server:call(?MODULE, pids) of
        Pids when is_list(Pids) -> [Pid || Pid <- Pids, is_pid(Pid)]
    end.

%% Called by a session when what is saved about it changed.
-spec keep(shikisha_store:entry()) -> ok.
keep(Entry) ->
    gen_server:cast(?MODULE, {keep, self(), Entry}).

%% Called by a session whose `claude` exited for good.
-spec forget(shikisha_session:id()) -> ok.
forget(Id) ->
    gen_server:cast(?MODULE, {forget, self(), Id}).

%% Only a daemon saves its sessions. Without a socket nothing is kept.
-spec file() -> binary() | undefined.
file() ->
    case socket() of
        undefined -> undefined;
        Socket -> shikisha_store:beside(Socket)
    end.

%% Where a session keeps its log, beside its entry in the sessions file.
-spec history(shikisha_session:id()) -> binary() | undefined.
history(Id) ->
    case socket() of
        undefined -> undefined;
        Socket -> shikisha_history:path(Socket, Id)
    end.

socket() ->
    case application:get_env(shikisha, socket) of
        {ok, Socket} when is_binary(Socket) -> Socket;
        {ok, Socket} when is_list(Socket) -> unicode_chars(Socket);
        _ -> undefined
    end.

unicode_chars(Path) ->
    case unicode:characters_to_binary(chars(Path)) of
        Socket when is_binary(Socket) -> Socket;
        _ -> undefined
    end.

chars(Path) ->
    [Char || Char <- Path, is_integer(Char)].

init([]) ->
    %% Without a reading the memory limit lets every session through.
    _ =
        shikisha_admission:free_mb() =:= undefined andalso
            ?LOG_WARNING(#{msg => free_memory_unknown}),
    File = file(),
    Known = [adopt(Pid) || Pid <- shikisha_session_sup:pids()],
    Sessions = #{Id => Pid || {Id, Pid, _} <- Known},
    Running = #{Id => Entry || {Id, _, #{} = Entry} <- Known},
    {Loaded, Entries} = saved(File),
    Saved = [Entry || #{id := Id} = Entry <- Entries, not is_map_key(Id, Sessions)],
    Ids = maps:keys(Sessions) ++ [Id || #{id := Id} <- Saved],
    ok = tidy(Loaded, Ids),
    State = #{
        next => next(lists:max([0 | Ids])), sessions => Sessions, saved => Running, file => File
    },
    {ok, persist(restore(Saved, State))}.

saved(undefined) ->
    {false, []};
saved(File) ->
    case shikisha_store:load(File) of
        {ok, Entries} -> {true, Entries};
        {error, Reason} -> {false, aside(File, Reason)}
    end.

%% The logs of sessions that are neither saved nor running are of none that
%% will come back. When the sessions file could not be read, nothing is known
%% about them and they stay.
tidy(true, Ids) ->
    case socket() of
        undefined -> ok;
        Socket -> shikisha_history:keep_only(Socket, Ids)
    end;
tidy(false, _Ids) ->
    ok.

%% A file this build cannot read is not this build's to overwrite: a newer
%% build may have written it. It is moved out of the way and kept, and the
%% logs of its sessions with it: the ids start again from 1, and a new
%% session would write over the log of an old one.
aside(File, Reason) ->
    Moved = file:rename(File, <<File/binary, ".bad">>),
    Logs = logs_aside(),
    ?LOG_WARNING(#{
        msg => sessions_file_unreadable, reason => kind(Reason), moved => Moved, logs => Logs
    }),
    [].

logs_aside() ->
    case socket() of
        undefined ->
            ok;
        Socket ->
            Dir = shikisha_history:beside(Socket),
            ok = shikisha_history:empty(<<Dir/binary, ".bad">>),
            file:rename(Dir, <<Dir/binary, ".bad">>)
    end.

next(Highest) when is_integer(Highest) ->
    Highest + 1.

handle_call({start, Opts}, _From, #{next := Id, sessions := Sessions} = State) when is_map(Opts) ->
    Asked = maps:with([agent, cwd, prompt, model, mode, args, owner, conductor, inputs], Opts),
    case admit(Asked#{id => Id}, maps:values(Sessions)) of
        {ok, Pid} ->
            _ = monitor(process, Pid),
            ?LOG_INFO(#{msg => session_started, id => Id}),
            {reply, {ok, Id}, State#{next := Id + 1, sessions := Sessions#{Id => Pid}}};
        {error, Reason} ->
            {reply, {error, Reason}, State}
    end;
handle_call({stop, Id}, _From, #{sessions := Sessions, saved := Saved} = State) ->
    case Sessions of
        #{Id := Pid} ->
            ok = close(Id, Pid),
            ok = unkept(Id),
            Left = State#{sessions := maps:remove(Id, Sessions), saved := maps:remove(Id, Saved)},
            {reply, ok, persist(Left)};
        #{} ->
            {reply, {error, not_found}, State}
    end;
%% What a session last sent may still be on its way here, so each one is
%% asked before it is closed. One that has exited answers `none`.
handle_call({stop_all, How}, _From, #{sessions := Sessions, saved := Saved} = State) ->
    Kept =
        case How of
            keep ->
                Waiting = maps:without(maps:keys(Sessions), Saved),
                Running = #{Id => Entry || Id := Pid <- Sessions, #{} = Entry <- [entry(Pid)]},
                maps:merge(Waiting, Running);
            forget ->
                #{}
        end,
    _ = [close(Id, Pid) || Id := Pid <- Sessions],
    ok = forgotten(How),
    {reply, maps:size(Kept), persist(State#{sessions := #{}, saved := Kept})};
handle_call({pid, Id}, _From, #{sessions := Sessions} = State) ->
    {reply, maps:find(Id, Sessions), State};
handle_call(pids, _From, #{sessions := Sessions} = State) ->
    {reply, maps:values(Sessions), State}.

%% Only the process that is the session may change what is saved about it. A
%% session that was closed is no longer in `sessions`, so what it sent before
%% it died cannot bring it back.
handle_cast({keep, Pid, #{id := Id} = Entry}, #{sessions := Sessions, saved := Saved} = State) ->
    case Sessions of
        #{Id := Pid} when map_get(Id, Saved) =:= Entry -> {noreply, State};
        #{Id := Pid} -> {noreply, persist(State#{saved := Saved#{Id => Entry}})};
        #{} -> {noreply, State}
    end;
handle_cast({forget, Pid, Id}, #{sessions := Sessions, saved := Saved} = State) ->
    case Sessions of
        #{Id := Pid} when is_map_key(Id, Saved) ->
            {noreply, persist(State#{saved := maps:remove(Id, Saved)})};
        #{} ->
            {noreply, State}
    end;
handle_cast(_Request, State) ->
    {noreply, State}.

%% Only a session that died by itself gets here: `stop` and `stop_all` take
%% theirs out of `sessions` first. It is gone, so it is not resumed either.
handle_info({'DOWN', _Ref, process, Pid, _Reason}, #{sessions := Sessions} = State) ->
    case [Id || Id := Other <- Sessions, Other =:= Pid] of
        [Id] ->
            #{saved := Saved} = State,
            ok = gone(Id),
            ok = unkept(Id),
            Left = State#{sessions := maps:remove(Id, Sessions), saved := maps:remove(Id, Saved)},
            {noreply, persist(Left)};
        [] ->
            {noreply, State}
    end;
handle_info(_Info, State) ->
    {noreply, State}.

close(Id, Pid) ->
    ok = shikisha_session_sup:stop(Pid),
    gone(Id).

%% A session leaves its log on disk where it leaves the sessions file.
unkept(Id) ->
    case history(Id) of
        undefined -> ok;
        File -> shikisha_history:delete(File)
    end.

forgotten(forget) ->
    case socket() of
        undefined -> ok;
        Socket -> shikisha_history:forget(Socket)
    end;
forgotten(keep) ->
    ok.

gone(Id) ->
    _ = [Watcher ! {shikisha, Id, gone} || Watcher <- pg:get_members(shikisha, watchers)],
    ok.

code_change(_Vsn, State, _Extra) ->
    {ok, State}.

adopt(Pid) ->
    _ = monitor(process, Pid),
    #{id := Id} = shikisha_session:request(Pid, info),
    {Id, Pid, entry(Pid)}.

entry(Pid) ->
    try
        shikisha_session:request(Pid, entry)
    catch
        exit:_ -> none
    end.

restore([Entry | Entries], State) ->
    restore(Entries, revive(Entry, State));
restore([], State) ->
    State.

%% A session that cannot start now stays saved and the next daemon tries
%% again, unless its directory is gone: `claude` resumes a session only from
%% the directory it ran in.
revive(#{id := Id} = Entry, #{sessions := Sessions, saved := Saved} = State) ->
    case admit((resumed(Entry))#{restored => true}, maps:values(Sessions)) of
        {ok, Pid} ->
            _ = monitor(process, Pid),
            ?LOG_INFO(#{msg => session_restored, id => Id}),
            State#{sessions := Sessions#{Id => Pid}, saved := Saved#{Id => Entry}};
        {error, {not_a_directory, _}} ->
            ?LOG_WARNING(#{msg => session_dropped, id => Id, reason => not_a_directory}),
            ok = unkept(Id),
            State;
        {error, Reason} ->
            ?LOG_WARNING(#{msg => session_not_restored, id => Id, reason => kind(Reason)}),
            State#{saved := Saved#{Id => Entry}}
    end.

%% An empty mode or model means none was picked, which a session says by
%% leaving the key out.
resumed(Entry) ->
    #{Key => Value || Key := Value <- Entry, Value =/= ~""}.

kind({Kind, _}) when is_atom(Kind) -> Kind;
kind(Kind) when is_atom(Kind) -> Kind;
kind(_) -> unknown.

persist(#{file := undefined} = State) ->
    State;
persist(#{file := File, saved := Saved} = State) ->
    case shikisha_store:save(File, maps:values(Saved)) of
        ok -> State;
        {error, Reason} -> unsaved(Reason, State)
    end.

unsaved(Reason, State) ->
    ?LOG_WARNING(#{msg => sessions_not_saved, reason => Reason}),
    State.

admit(Opts, Pids) ->
    maybe
        {ok, Agent} ?= agent(Opts),
        ok ?= texts(Opts),
        ok ?= flows(Opts),
        ok ?= mode(Agent, Opts),
        ok ?= model(Agent, Opts),
        {ok, Cwd} ?= directory(Opts),
        {ok, Command} ?= command(Agent),
        ok ?= prepared(Agent),
        ok ?= shikisha_admission:check(load(Pids)),
        shikisha_session_sup:start(Opts#{agent => Agent, cwd => Cwd, command => Command})
    end.

%% The agent is a name from a peer or from the sessions file until it is
%% matched here.
agent(Opts) ->
    case shikisha_driver:agent(maps:get(agent, Opts, claude)) of
        {ok, Agent} -> {ok, Agent};
        error -> {error, invalid_agent}
    end.

texts(Opts) ->
    case
        lists:all(fun shikisha_proto:valid/1, maps:values(maps:with([cwd, prompt, model], Opts)))
    of
        true -> ok;
        false -> {error, invalid_text}
    end.

flows(Opts) ->
    case [Flow || Flow <- maps:values(maps:with([owner, conductor], Opts)), not counted(Flow)] of
        [] -> ok;
        [_ | _] -> {error, invalid_flow}
    end.

counted(Flow) -> is_integer(Flow) andalso Flow > 0.

%% A model the agent may not be given is refused, not dropped: the operator
%% asked for that one.
model(Agent, #{model := Model}) when Model =/= ~"" ->
    case shikisha_driver:model(Agent, Model) of
        Model -> ok;
        _ -> {error, invalid_model}
    end;
model(_Agent, _Opts) ->
    ok.

mode(Agent, #{mode := Mode}) ->
    case lists:member(Mode, shikisha_driver:modes(Agent)) of
        true -> ok;
        false -> {error, invalid_mode}
    end;
mode(_Agent, #{}) ->
    ok.

directory(Opts) ->
    case Opts of
        #{cwd := Cwd} -> existing(Cwd);
        #{} -> here()
    end.

existing(Cwd) ->
    case filelib:is_dir(Cwd) of
        true -> {ok, Cwd};
        false -> {error, {not_a_directory, Cwd}}
    end.

here() ->
    {ok, Here} = file:get_cwd(),
    case unicode:characters_to_binary(Here) of
        Cwd when is_binary(Cwd) -> {ok, Cwd};
        _ -> {error, {not_a_directory, Here}}
    end.

command(Agent) ->
    case application:get_env(shikisha, setting(Agent), shikisha_driver:command(Agent)) of
        [Name | Fixed] when is_list(Name) ->
            found([Char || Char <- Name, is_integer(Char)], Fixed)
    end.

setting(claude) -> claude_cmd;
setting(opencode) -> opencode_cmd;
setting(vibe) -> vibe_cmd;
setting(pi) -> pi_cmd.

%% pi runs every call it is given unless shikisha's gate is loaded, so the
%% gate is written before pi starts and pi is not started without it.
prepared(pi) -> shikisha_pi:install();
prepared(_Agent) -> ok.

found(Name, Fixed) ->
    case os:find_executable(Name) of
        false -> {error, {not_found, Name}};
        Executable -> {ok, [Executable | Fixed]}
    end.

load(Pids) ->
    States = [State || Pid <- Pids, #{state := State} <- [shikisha_session:request(Pid, info)]],
    #{
        live => length([State || State <- States, State =/= exited]),
        max => application:get_env(shikisha, max_sessions, 4),
        free_mb => shikisha_admission:free_mb(),
        min_free_mb => application:get_env(shikisha, min_free_mb, 1500)
    }.
