-module(shikisha_flows).
-behaviour(gen_server).

-include_lib("kernel/include/logger.hrl").

-export([start_link/0, start/1, child/1, pid/1, list/0, list/1, keep/1, forget/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, code_change/3]).

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% Starts a flow and answers its id, or why it could not start. A build of
%% a plan flow is given that flow's directory and its last plan, read here:
%% the flow cannot ask the registry while the registry starts it.
-spec start(map()) -> {ok, shikisha_flow:id()} | {error, term()}.
start(#{kind := build, plan := Plan} = Opts) ->
    case planned(Plan) of
        {ok, Cwd, Spec, Base, Parent} ->
            Given = Opts#{cwd => Cwd, spec => Spec},
            Since = maps:from_list(
                [{since, Base} || is_binary(Base)] ++ [{parent, Parent} || is_integer(Parent)]
            ),
            started(
                maps:merge(maps:without([plan, task, since, promoted, parent], Given), Since)
            );
        {error, Reason} ->
            {error, Reason}
    end;
start(Opts) ->
    started(maps:without([spec, since, promoted, parent], Opts)).

%% A flow a conductor's proposal starts: a plan from its title and spec, or
%% a build or task from the spec the conductor's flow read itself, marked
%% with the conductor as its parent. Never reached from a peer: `start/1`
%% drops a spec and a parent.
-spec child(map()) -> {ok, shikisha_flow:id()} | {error, term()}.
child(#{kind := plan, cwd := Cwd, parent := Parent} = Opts) when
    is_binary(Cwd), is_integer(Parent)
->
    started(maps:with([kind, cwd, task, parent], Opts));
child(#{kind := Kind, spec := Spec, cwd := Cwd, parent := Parent} = Opts) when
    (Kind =:= build orelse Kind =:= task), is_binary(Spec), is_binary(Cwd), is_integer(Parent)
->
    started(maps:with([kind, spec, cwd, size, task, promoted, parent], Opts)).

started(Opts) ->
    case gen_server:call(?MODULE, {start, Opts}, infinity) of
        {ok, Id} when is_integer(Id), Id > 0 -> {ok, Id};
        {error, Reason} -> {error, Reason}
    end.

%% A plan flow the operator approved, and the plan it ended with, as the
%% flow kept it.
planned(Id) ->
    case shikisha:flow(Id) of
        #{kind := plan, state := done, reason := approved, cwd := Cwd, home := Home, round := Round} =
                Info ->
            Name = iolist_to_binary([~"plan-", integer_to_binary(Round), ~".md"]),
            case shikisha_flow_file:written(shikisha_flow_file:path(Home, Name)) of
                {ok, Spec} ->
                    {ok, Cwd, Spec, maps:get(base, Info, none), maps:get(parent, Info, none)};
                {error, Reason} ->
                    {error, Reason}
            end;
        #{} ->
            {error, not_approved};
        {error, Reason} ->
            {error, Reason}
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
    list(infinity).

%% Leaves out a flow that does not answer within `Ms`.
-spec list(timeout()) -> [shikisha_flow:info()].
list(Ms) ->
    Pids =
        case gen_server:call(?MODULE, pids) of
            Given when is_list(Given) -> [Pid || Pid <- Given, is_pid(Pid)]
        end,
    infos(Pids, Ms).

infos([], _Ms) ->
    [];
infos([Pid | Pids], Ms) ->
    case shikisha_flow:info(Pid, Ms) of
        {error, no_flow} -> infos(Pids, Ms);
        Info -> [Info | infos(Pids, Ms)]
    end.

%% Called by a flow when what is saved about it changed.
-spec keep(shikisha_flow_store:entry()) -> ok.
keep(Entry) ->
    gen_server:cast(?MODULE, {keep, self(), Entry}).

%% Called by a flow that ended: there is nothing to go on with.
-spec forget(shikisha_flow:id()) -> ok.
forget(Id) ->
    gen_server:cast(?MODULE, {forget, self(), Id}).

%% Flows that run already, after a restart of this process, are taken over.
%% The flows the last daemon saved go on where they were; one that cannot
%% start is dropped. A file this build cannot read is moved aside.
init([]) ->
    File = file(),
    Running =
        #{
            Id => Pid
         || Pid <- shikisha_flow_sup:pids(),
            #{id := Id} <- [shikisha_flow:info(Pid, 1000)],
            is_integer(Id)
        },
    _ = [monitor(process, Pid) || _ := Pid <- Running],
    Entries = loaded(File),
    Saved = #{Id => Entry || #{id := Id} = Entry <- Entries},
    Ids = maps:keys(Running) ++ maps:keys(Saved),
    Next =
        case lists:max([0 | Ids]) of
            Highest when is_integer(Highest) -> Highest + 1
        end,
    State = #{next => Next, flows => Running, file => File, saved => #{}},
    Kept = maps:with(maps:keys(Running), Saved),
    Resumed = resume([Entry || Id := Entry <- Saved, not is_map_key(Id, Running)], State#{
        saved := Kept
    }),
    {ok, persist(Resumed)}.

resume([#{id := Id} = Entry | Entries], #{flows := Flows, saved := Saved} = State) ->
    case shikisha_flow_sup:start(Id, #{resume => Entry}) of
        {ok, Pid} when is_pid(Pid) ->
            _ = monitor(process, Pid),
            resume(Entries, State#{flows := Flows#{Id => Pid}, saved := Saved#{Id => Entry}});
        Other ->
            ?LOG_WARNING(#{msg => flow_not_resumed, flow => Id, reason => reason(Other)}),
            resume(Entries, State)
    end;
resume([], State) ->
    State.

reason({error, {shutdown, Reason}}) when is_atom(Reason) -> Reason;
reason(Reason) when is_atom(Reason) -> Reason;
reason(_Other) -> unknown.

loaded(undefined) ->
    [];
loaded(File) ->
    case shikisha_flow_store:load(File) of
        {ok, Entries} ->
            Entries;
        {error, Reason} ->
            Moved = file:rename(File, <<File/binary, ".bad">>),
            ?LOG_WARNING(#{msg => flows_file_unreadable, reason => reason(Reason), moved => Moved}),
            []
    end.

%% Only a daemon saves its flows.
file() ->
    case application:get_env(shikisha, socket) of
        {ok, Socket} when is_binary(Socket) -> shikisha_flow_store:beside(Socket);
        {ok, [_ | _] = Socket} -> shikisha_flow_store:beside([C || C <- Socket, is_integer(C)]);
        _ -> undefined
    end.

handle_call({start, Opts}, _From, #{next := Id, flows := Flows} = State) when is_map(Opts) ->
    Given = maps:with(
        [kind, cwd, task, spec, since, from, author, reviewer, size, promoted, parent], Opts
    ),
    case shikisha_flow_sup:start(Id, Given) of
        {ok, Pid} when is_pid(Pid) ->
            _ = monitor(process, Pid),
            {reply, {ok, Id}, State#{next := Id + 1, flows := Flows#{Id => Pid}}};
        {error, {shutdown, Reason}} ->
            {reply, {error, Reason}, State#{next := Id + 1}};
        {error, Reason} ->
            {reply, {error, Reason}, State#{next := Id + 1}}
    end;
handle_call({pid, Id}, _From, #{flows := Flows} = State) ->
    {reply, maps:find(Id, Flows), State};
handle_call(pids, _From, #{flows := Flows} = State) ->
    {reply, [Pid || _ := Pid <- maps:iterator(Flows, ordered)], State};
handle_call(_Request, _From, State) ->
    {reply, {error, unsupported}, State}.

%% Only the process that is the flow may change what is saved about it.
handle_cast({keep, Pid, #{id := Id} = Entry}, #{flows := Flows, saved := Saved} = State) ->
    case Flows of
        #{Id := Pid} -> {noreply, persist(State#{saved := Saved#{Id => Entry}})};
        #{} -> {noreply, State}
    end;
handle_cast({forget, Pid, Id}, #{flows := Flows, saved := Saved} = State) ->
    case Flows of
        #{Id := Pid} -> {noreply, persist(State#{saved := maps:remove(Id, Saved)})};
        #{} -> {noreply, State}
    end;
handle_cast(_Request, State) ->
    {noreply, State}.

%% A flow that stopped without ending, as with the daemon, stays saved.
handle_info({'DOWN', _Ref, process, Pid, _Reason}, #{flows := Flows} = State) ->
    {noreply, State#{flows := #{Id => Other || Id := Other <- Flows, Other =/= Pid}}};
handle_info(_Info, State) ->
    {noreply, State}.

%% A registry from before flows were saved saves from now on.
code_change(_Old, State, _Extra) ->
    {ok, maps:merge(#{file => file(), saved => #{}}, State)}.

persist(#{file := undefined} = State) ->
    State;
persist(#{file := File, saved := Saved} = State) ->
    case shikisha_flow_store:save(File, maps:values(Saved)) of
        ok ->
            State;
        {error, Reason} ->
            ?LOG_WARNING(#{msg => flows_not_saved, reason => reason(Reason)}),
            State
    end.
