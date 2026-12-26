-module(shikisha_flows).
-behaviour(gen_server).

-export([start_link/0, start/1, pid/1, list/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, code_change/3]).

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% Starts a flow and answers its id, or why it could not start.
-spec start(map()) -> {ok, shikisha_flow:id()} | {error, term()}.
start(Opts) ->
    case gen_server:call(?MODULE, {start, Opts}, infinity) of
        {ok, Id} when is_integer(Id), Id > 0 -> {ok, Id};
        {error, Reason} -> {error, Reason}
    end.

-spec pid(shikisha_flow:id()) -> {ok, pid()} | error.
pid(Id) ->
    case gen_server:call(?MODULE, {pid, Id}) of
        {ok, Pid} when is_pid(Pid) -> {ok, Pid};
        error -> error
    end.

%% In the order of their ids.
-spec list() -> [shikisha_flow:info()].
list() ->
    Pids =
        case gen_server:call(?MODULE, pids) of
            Given when is_list(Given) -> [Pid || Pid <- Given, is_pid(Pid)]
        end,
    infos(Pids).

infos([]) ->
    [];
infos([Pid | Pids]) ->
    case shikisha_flow:info(Pid) of
        {error, no_flow} -> infos(Pids);
        Info -> [Info | infos(Pids)]
    end.

init([]) ->
    {ok, #{next => 1, flows => #{}}}.

handle_call(
    {start, #{cwd := Cwd, task := Task} = Opts}, _From, #{next := Id, flows := Flows} = State
) when
    is_binary(Cwd), is_binary(Task)
->
    Given = maps:with([cwd, task, author, reviewer], Opts),
    case shikisha_flow_sup:start(Id, Given) of
        {ok, Pid} when is_pid(Pid) ->
            _ = monitor(process, Pid),
            {reply, {ok, Id}, State#{next := Id + 1, flows := Flows#{Id => Pid}}};
        {error, {shutdown, Reason}} ->
            {reply, {error, Reason}, State#{next := Id + 1}};
        {error, Reason} ->
            {reply, {error, Reason}, State#{next := Id + 1}}
    end;
handle_call({start, _Opts}, _From, State) ->
    {reply, {error, invalid_text}, State};
handle_call({pid, Id}, _From, #{flows := Flows} = State) ->
    {reply, maps:find(Id, Flows), State};
handle_call(pids, _From, #{flows := Flows} = State) ->
    {reply, [Pid || _ := Pid <- maps:iterator(Flows, ordered)], State};
handle_call(_Request, _From, State) ->
    {reply, {error, unsupported}, State}.

handle_cast(_Request, State) ->
    {noreply, State}.

handle_info({'DOWN', _Ref, process, Pid, _Reason}, #{flows := Flows} = State) ->
    {noreply, State#{flows := #{Id => Other || Id := Other <- Flows, Other =/= Pid}}};
handle_info(_Info, State) ->
    {noreply, State}.

code_change(_Old, State, _Extra) ->
    {ok, State}.
