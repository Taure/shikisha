-module(shikisha_fleet).
-behaviour(gen_server).

-include_lib("kernel/include/logger.hrl").

-export([start_link/0, start/1, stop/1, pid/1, pids/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-type opts() :: #{
    cwd => binary(),
    prompt => binary(),
    model => binary(),
    mode => binary(),
    args => [string()]
}.
-type refusal() ::
    shikisha_admission:refusal()
    | {not_a_directory, binary()}
    | {not_found, string()}
    | invalid_text
    | invalid_mode.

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

-spec stop(shikisha_session:id()) -> ok | {error, not_found}.
stop(Id) ->
    case gen_server:call(?MODULE, {stop, Id}) of
        ok -> ok;
        {error, not_found} -> {error, not_found}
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

init([]) ->
    Known = [adopt(Pid) || Pid <- shikisha_session_sup:pids()],
    Ids = [Id || {Id, _} <- Known, is_integer(Id)],
    {ok, #{next => next(lists:max([0 | Ids])), sessions => maps:from_list(Known)}}.

next(Highest) when is_integer(Highest) ->
    Highest + 1.

handle_call({start, Opts}, _From, #{next := Id, sessions := Sessions} = State) ->
    case admit(Opts#{id => Id}, maps:values(Sessions)) of
        {ok, Pid} ->
            _ = monitor(process, Pid),
            ?LOG_INFO(#{msg => session_started, id => Id}),
            {reply, {ok, Id}, State#{next := Id + 1, sessions := Sessions#{Id => Pid}}};
        {error, Reason} ->
            {reply, {error, Reason}, State}
    end;
handle_call({stop, Id}, _From, #{sessions := Sessions} = State) ->
    case Sessions of
        #{Id := Pid} ->
            ok = shikisha_session_sup:stop(Pid),
            {reply, ok, State};
        #{} ->
            {reply, {error, not_found}, State}
    end;
handle_call({pid, Id}, _From, #{sessions := Sessions} = State) ->
    {reply, maps:find(Id, Sessions), State};
handle_call(pids, _From, #{sessions := Sessions} = State) ->
    {reply, maps:values(Sessions), State}.

handle_cast(_Request, State) ->
    {noreply, State}.

handle_info({'DOWN', _Ref, process, Pid, _Reason}, #{sessions := Sessions} = State) ->
    Left = #{Id => Other || Id := Other <- Sessions, Other =/= Pid},
    _ = [
        Watcher ! {shikisha, Id, gone}
     || Id := Other <- Sessions, Other =:= Pid, Watcher <- pg:get_members(shikisha, watchers)
    ],
    {noreply, State#{sessions := Left}};
handle_info(_Info, State) ->
    {noreply, State}.

adopt(Pid) ->
    _ = monitor(process, Pid),
    #{id := Id} = shikisha_session:request(Pid, info),
    {Id, Pid}.

admit(Opts, Pids) ->
    maybe
        ok ?= texts(Opts),
        ok ?= mode(Opts),
        {ok, Cwd} ?= directory(Opts),
        {ok, Command} ?= command(),
        ok ?= shikisha_admission:check(load(Pids)),
        shikisha_session_sup:start(Opts#{cwd => Cwd, command => Command})
    end.

texts(Opts) ->
    case
        lists:all(fun shikisha_proto:valid/1, maps:values(maps:with([cwd, prompt, model], Opts)))
    of
        true -> ok;
        false -> {error, invalid_text}
    end.

mode(#{mode := Mode}) ->
    case lists:member(Mode, shikisha_proto:modes()) of
        true -> ok;
        false -> {error, invalid_mode}
    end;
mode(#{}) ->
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

command() ->
    case application:get_env(shikisha, claude_cmd, ["claude"]) of
        [Name | Fixed] when is_list(Name) ->
            found([Char || Char <- Name, is_integer(Char)], Fixed)
    end.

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
