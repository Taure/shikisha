-module(shikisha_flow).
-behaviour(gen_statem).

-include_lib("kernel/include/logger.hrl").

-export([start_link/2, info/1, decide/2]).
-export([roles/1, verdict/1, mode/1, prompt/1]).
-export([init/1, callback_mode/0, handle_event/4, code_change/4]).

-type id() :: pos_integer().
-type state() :: briefing | authoring | reviewing | at_gate | done | rejected | failed.
-type role() :: author | reviewer.
-type decision() :: approve | {reject, binary()} | {back, binary()}.
-type opts() :: #{
    cwd => binary(),
    task => binary(),
    from => shikisha_session:id(),
    author => term(),
    reviewer => term()
}.
-type info() :: #{
    id := id(),
    state := state(),
    round := pos_integer(),
    reason := term(),
    cwd := binary(),
    dir := binary(),
    author := shikisha_driver:agent(),
    reviewer := shikisha_driver:agent(),
    sessions := #{role() => shikisha_session:id()},
    from := shikisha_session:id() | none
}.
-type prompt() ::
    {brief, binary()}
    | {author, binary(), binary()}
    | {reviewer, binary(), binary(), binary()}
    | {revise, binary(), binary()}
    | {back, binary(), binary()}
    | {missing, binary()}
    | {no_verdict, binary()}.

-export_type([id/0, state/0, decision/0, opts/0, info/0]).

-define(POLL_MS, 5000).
-define(WORKING(State), (State =:= briefing orelse State =:= authoring orelse State =:= reviewing)).
-define(ROUNDS, 3).
-define(ROLES, #{author => opencode, reviewer => vibe}).
-define(FAMILIES, #{claude => ~"claude", opencode => ~"kimi", vibe => ~"mistral"}).

-spec start_link(id(), opts()) -> gen_statem:start_ret().
start_link(Id, Opts) ->
    gen_statem:start_link(?MODULE, {Id, Opts}, []).

-spec info(pid()) -> info() | {error, no_flow}.
info(Pid) ->
    try
        call(Pid, info)
    catch
        exit:_ -> {error, no_flow}
    end.

-spec decide(pid(), decision()) -> ok | {error, atom()}.
decide(Pid, Decision) ->
    try call(Pid, {decide, Decision}) of
        ok -> ok;
        {error, Reason} when is_atom(Reason) -> {error, Reason}
    catch
        exit:_ -> {error, no_flow}
    end.

%% No spec: what comes back depends on the request (`info()` for `info`,
%% otherwise `ok` or `{error, atom()}`), so each caller says what it expects.
call(Pid, Request) ->
    gen_statem:call(Pid, Request).

%% The agents of the two roles: from `Opts`, else the `flow_roles` env, else
%% opencode writes and vibe reviews. A name is matched against the closed set
%% of agents. Two agents of one model family are refused: a review by the
%% model that wrote the work is no review.
-spec roles(map()) ->
    {ok, shikisha_driver:agent(), shikisha_driver:agent()} | {error, invalid_agent | same_family}.
roles(Opts) ->
    Env =
        case application:get_env(shikisha, flow_roles) of
            {ok, #{} = Roles} -> maps:merge(?ROLES, Roles);
            _ -> ?ROLES
        end,
    Name = fun(Role) -> maps:get(Role, Opts, maps:get(Role, Env)) end,
    case {shikisha_driver:agent(Name(author)), shikisha_driver:agent(Name(reviewer))} of
        {{ok, Author}, {ok, Reviewer}} ->
            case family(Author) =:= family(Reviewer) of
                true -> {error, same_family};
                false -> {ok, Author, Reviewer}
            end;
        _ ->
            {error, invalid_agent}
    end.

family(Agent) ->
    Families =
        case application:get_env(shikisha, flow_families) of
            {ok, #{} = Given} -> maps:merge(?FAMILIES, Given);
            _ -> ?FAMILIES
        end,
    maps:get(Agent, Families, atom_to_binary(Agent)).

%% The mode a reviewer starts in: one that asks before it changes anything,
%% where its agent has one.
-spec mode(shikisha_driver:agent()) -> binary() | none.
mode(Agent) ->
    Modes = shikisha_driver:modes(Agent),
    case [Mode || Mode <- [~"ask", ~"default"], lists:member(Mode, Modes)] of
        [Mode | _] -> Mode;
        [] -> none
    end.

%% The verdict is the last line of a review that is not blank, and nothing
%% but one of the two exact lines counts.
-spec verdict(binary()) -> accept | revise | none.
verdict(Review) ->
    Lines = [Line || Line <- binary:split(Review, [~"\n", ~"\r\n"], [global]), not blank(Line)],
    case lists:reverse(Lines) of
        [Last | _] when is_binary(Last) ->
            case string:trim(Last) of
                ~"VERDICT: ACCEPT" -> accept;
                ~"VERDICT: REVISE" -> revise;
                _ -> none
            end;
        _ ->
            none
    end.

blank(Line) ->
    string:trim(Line) =:= <<>>.

%% The prompts of a plan flow. Each names the file to write on its last
%% line, so that nothing is pasted from one session into another.
-spec prompt(prompt()) -> binary().
prompt({brief, Spec}) ->
    iolist_to_binary([
        ~"Hand what we talked about over to a shikisha plan flow. Another model will plan the ",
        ~"work from what you write, and a third will review that plan. Write a spec of what we ",
        ~"decided, short enough to read in two minutes, under these headings: Goal, Decisions, ",
        ~"Constraints, Out of scope, Done when, Open questions. Write only what we agreed or ",
        ~"left open; do not plan the work. Change no file other than the spec.\n\n",
        written(Spec)
    ]);
prompt({author, Task, Plan}) ->
    iolist_to_binary([
        ~"You are the author in a shikisha plan flow. A different model reviews what you write.\n\n",
        ~"Task:\n\n",
        Task,
        ~"\n\nRead the repository's AGENTS.md or CLAUDE.md, and docs/adr/ if it has one. ",
        ~"Write a plan for the task: the goal, the approach, the files to change, the risks, ",
        ~"how it will be tested, and last a Tasks section: numbered steps, each small enough ",
        ~"to review on its own. Keep it lean. Change no file other than the plan.\n\n",
        written(Plan)
    ]);
prompt({reviewer, Task, Plan, Review}) ->
    iolist_to_binary([
        ~"You are the reviewer in a shikisha plan flow. A different model wrote a plan for this task:\n\n",
        Task,
        ~"\n\nRead the plan at ",
        Plan,
        ~" and the code it touches. Challenge it: what is wrong, missing or risky, ranked by ",
        ~"severity, each with what would break and a fix. Change no file other than the review. ",
        ~"The last line of the review must be exactly VERDICT: ACCEPT or VERDICT: REVISE.\n\n",
        written(Review)
    ]);
prompt({revise, Review, Plan}) ->
    iolist_to_binary([
        ~"The reviewer answered in ",
        Review,
        ~". Write a revised plan that answers every finding, or says why it does not. ",
        ~"Change no other file.\n\n",
        written(Plan)
    ]);
prompt({back, Note, Plan}) ->
    iolist_to_binary([
        ~"The operator sent the plan back with this note:\n\n",
        Note,
        ~"\n\nWrite a revised plan that answers it. Change no other file.\n\n",
        written(Plan)
    ]);
prompt({missing, File}) ->
    iolist_to_binary([~"The file was not written. Write it now.\n\n", written(File)]);
prompt({no_verdict, Review}) ->
    iolist_to_binary([
        ~"The review must end with a line that is exactly VERDICT: ACCEPT or VERDICT: REVISE. ",
        ~"Write it again with that line last.\n\n",
        written(Review)
    ]).

written(File) ->
    [~"Write to: ", File].

callback_mode() ->
    handle_event_function.

init({Id, Opts}) ->
    maybe
        {ok, Cwd, From} ?= source(Opts),
        {ok, Author, Reviewer} ?= roles(Opts),
        {ok, Dir} ?= shikisha_flow_file:dir(Cwd, Id),
        _ = shikisha_flow_file:exclude(Cwd),
        ok ?= pg:join(shikisha, watchers, self()),
        Data0 = #{
            id => Id,
            cwd => Cwd,
            dir => Dir,
            task => maps:get(task, Opts, <<>>),
            from => From,
            round => 1,
            rounds => rounds(),
            reason => none,
            agents => #{author => Author, reviewer => Reviewer},
            sessions => #{},
            step => none
        },
        ok ?=
            event(Data0, #{event => started, author => Author, reviewer => Reviewer, from => From}),
        begun(From, Data0)
    else
        {error, Reason} -> {stop, {shutdown, Reason}}
    end.

%% Where the flow works and what it starts from: a directory and a task, or
%% a session the operator talked the work through with, which writes the
%% spec first, in its own directory.
source(#{from := From}) when is_integer(From) ->
    case shikisha:info(From) of
        #{cwd := Cwd, state := State} when State =/= exited -> {ok, Cwd, From};
        #{} -> {error, exited};
        {error, _} -> {error, not_found}
    end;
source(#{cwd := Cwd, task := Task}) when is_binary(Cwd), is_binary(Task) ->
    maybe
        true ?= filelib:is_dir(Cwd) orelse {error, {not_a_directory, Cwd}},
        true ?= shikisha_proto:valid(Task) andalso string:trim(Task) =/= <<>> orelse
            {error, invalid_text},
        {ok, Cwd, none}
    end;
source(_Opts) ->
    {error, invalid_text}.

begun(none, #{task := Task} = Data) ->
    Plan = file(Data, plan),
    case open(author, prompt({author, Task, Plan}), Plan, Data) of
        {ok, Opened} -> {ok, authoring, Opened, poll()};
        {error, Reason} -> {stop, {shutdown, Reason}}
    end;
begun(From, #{dir := Dir} = Data) ->
    Spec = shikisha_flow_file:path(Dir, ~"spec.md"),
    Step = #{role => sparring, session => From, turns => 0, file => Spec, nudged => false},
    case give(prompt({brief, Spec}), Data#{step := Step}) of
        {ok, Given} -> {ok, briefing, Given, poll()};
        {error, Reason} -> {stop, {shutdown, Reason}}
    end.

rounds() ->
    case application:get_env(shikisha, flow_rounds) of
        {ok, Rounds} when is_integer(Rounds), Rounds > 0 -> Rounds;
        _ -> ?ROUNDS
    end.

poll() ->
    [{{timeout, poll}, ?POLL_MS, poll}].

handle_event({call, From}, info, State, Data) ->
    {keep_state_and_data, [{reply, From, described(State, Data)}]};
handle_event({call, From}, {decide, Decision}, at_gate, Data) ->
    decided(Decision, From, Data);
handle_event({call, From}, {decide, _}, State, _Data) when
    State =:= done; State =:= rejected; State =:= failed
->
    {keep_state_and_data, [{reply, From, {error, ended}}]};
handle_event({call, From}, {decide, _}, _State, _Data) ->
    {keep_state_and_data, [{reply, From, {error, not_at_gate}}]};
handle_event(
    info, {shikisha, Session, changed}, State, #{step := #{session := Session}} = Data
) when ?WORKING(State) ->
    settled(Session),
    checked(State, Data);
handle_event(info, {shikisha, Session, gone}, State, #{sessions := Sessions} = Data) when
    ?WORKING(State); State =:= at_gate
->
    Step =
        case Data of
            #{step := #{session := Stepped}} -> [Stepped];
            #{} -> []
        end,
    case lists:member(Session, Step ++ maps:values(Sessions)) of
        true -> failed(session_gone, Data);
        false -> keep_state_and_data
    end;
handle_event(internal, close, _State, Data) ->
    Closed = close(Data),
    notify(Closed),
    {keep_state, Closed};
handle_event(info, _Other, _State, _Data) ->
    keep_state_and_data;
handle_event({timeout, poll}, poll, State, Data) when ?WORKING(State) ->
    case checked(State, Data) of
        keep_state_and_data -> {keep_state_and_data, poll()};
        {next_state, Next, NewData} -> {next_state, Next, NewData, poll()};
        {next_state, Next, NewData, Actions} -> {next_state, Next, NewData, Actions ++ poll()}
    end;
handle_event({timeout, poll}, poll, _State, _Data) ->
    keep_state_and_data.

code_change(_Old, State, Data, _Extra) ->
    {ok, State, Data}.

%% A session says it changed for every line its CLI writes. One look covers
%% all that already came.
settled(Session) ->
    receive
        {shikisha, Session, changed} -> settled(Session)
    after 0 -> ok
    end.

%% A step is done when its session is idle after a turn it had not had when
%% the step was given to it.
checked(State, #{step := #{session := Session, turns := Turns}} = Data) ->
    case shikisha:info(Session) of
        #{state := idle, turns := Now} when Now > Turns -> finished(State, Data);
        #{state := exited} -> failed(session_exited, Data);
        #{} -> keep_state_and_data;
        {error, _} -> failed(session_gone, Data)
    end.

finished(briefing, #{step := #{file := Spec}} = Data) ->
    case read(Spec, Data) of
        {ok, _Bin} ->
            Task = <<"Plan the work described in the spec at ", Spec/binary, ".">>,
            Next = Data#{task := Task},
            Plan = file(Next, plan),
            to(authoring, author, prompt({author, Task, Plan}), Plan, Next);
        {error, Reason} ->
            again(Reason, Spec, Data)
    end;
finished(authoring, #{step := #{file := Plan}} = Data) ->
    case read(Plan, Data) of
        {ok, _Bin} ->
            Review = file(Data, review),
            #{task := Task} = Data,
            to(reviewing, reviewer, prompt({reviewer, Task, Plan, Review}), Review, Data);
        {error, Reason} ->
            again(Reason, Plan, Data)
    end;
finished(reviewing, #{step := #{file := Review}, round := Round, rounds := Rounds} = Data) ->
    case read(Review, Data) of
        {ok, Bin} ->
            Verdict = verdict(Bin),
            _ = event(Data, #{event => verdict, round => Round, verdict => Verdict}),
            case Verdict of
                accept ->
                    gate(accepted, Data);
                revise when Round < Rounds ->
                    Next = Data#{round := Round + 1},
                    Plan = file(Next, plan),
                    to(authoring, author, prompt({revise, Review, Plan}), Plan, Next);
                revise ->
                    gate(round_limit, Data);
                none ->
                    again(no_verdict, Review, Data)
            end;
        {error, Reason} ->
            again(Reason, Review, Data)
    end.

%% A step that did not leave what it was asked for is asked once more, and
%% then goes to the gate as it is.
again(Reason, File, #{step := #{nudged := false}} = Data) ->
    Prompt =
        case Reason of
            no_verdict -> {no_verdict, File};
            _ -> {missing, File}
        end,
    State = state_of(Data),
    case give(prompt(Prompt), Data) of
        {ok, Given} ->
            {next_state, State, Given#{step := (maps:get(step, Given))#{nudged := true}}};
        {error, Why} ->
            failed(Why, Data)
    end;
again(Reason, _File, Data) ->
    gate(Reason, Data).

state_of(#{step := #{role := sparring}}) -> briefing;
state_of(#{step := #{role := author}}) -> authoring;
state_of(#{step := #{role := reviewer}}) -> reviewing.

decided(approve, From, Data) ->
    ended(done, approved, #{}, From, Data);
decided({reject, Reason}, From, Data) when is_binary(Reason) ->
    case shikisha_proto:valid(Reason) of
        true -> ended(rejected, rejected, #{note => Reason}, From, Data);
        false -> {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
decided({back, Note}, From, #{round := Round} = Data) when is_binary(Note), Note =/= <<>> ->
    case shikisha_proto:valid(Note) of
        true ->
            _ = event(Data, #{event => decision, decision => back, note => Note}),
            Next = Data#{round := Round + 1},
            Plan = file(Next, plan),
            case to(authoring, author, prompt({back, Note, Plan}), Plan, Next) of
                {next_state, authoring, Moved, Actions} ->
                    {next_state, authoring, Moved, [{reply, From, ok} | Actions]};
                {next_state, failed, Failed} ->
                    {next_state, failed, Failed, [{reply, From, {error, failed}}]}
            end;
        false ->
            {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
decided(_Decision, From, _Data) ->
    {keep_state_and_data, [{reply, From, {error, invalid_text}}]}.

%% The operator is answered before the sessions are closed: stopping one
%% can take seconds. The close is the next event, before any other.
ended(State, Decision, Extra, From, Data) ->
    _ = event(Data, Extra#{event => decision, decision => Decision}),
    {next_state, State, Data#{reason := Decision}, [
        {reply, From, ok}, {next_event, internal, close}
    ]}.

gate(Reason, Data) ->
    _ = event(Data, #{event => gate, reason => Reason}),
    notify(Data),
    {next_state, at_gate, Data#{reason := Reason, step := none}}.

failed(Reason, Data) ->
    ?LOG_WARNING(#{msg => flow_failed, flow => maps:get(id, Data), reason => Reason}),
    _ = event(Data, #{event => failed, reason => text(Reason)}),
    Closed = close(Data),
    notify(Data),
    {next_state, failed, Closed#{reason := Reason, step := none}}.

%% Hands the next step to the session of `Role`, opening it the first time.
to(State, Role, Prompt, File, #{sessions := Sessions} = Data) ->
    Given =
        case Sessions of
            #{Role := Session} -> sent(Role, Session, Prompt, File, Data);
            #{} -> open(Role, Prompt, File, Data)
        end,
    case Given of
        {ok, Next} ->
            notify(Next),
            {next_state, State, Next, poll()};
        {error, Reason} ->
            failed(Reason, Data)
    end.

open(Role, Prompt, File, #{agents := Agents, sessions := Sessions, cwd := Cwd} = Data) ->
    Agent = maps:get(Role, Agents),
    Mode =
        case Role of
            reviewer -> mode(Agent);
            author -> none
        end,
    Opts = maps:merge(
        #{agent => Agent, cwd => Cwd, prompt => Prompt},
        maps:from_list([{mode, Mode} || Mode =/= none])
    ),
    case shikisha:start_session(Opts) of
        {ok, Session} ->
            _ = event(Data, #{event => step, role => Role, agent => Agent, session => Session}),
            Step = #{role => Role, session => Session, turns => 0, file => File, nudged => false},
            {ok, Data#{sessions := Sessions#{Role => Session}, step := Step}};
        {error, Reason} ->
            {error, Reason}
    end.

sent(Role, Session, Prompt, File, Data) ->
    Step = #{role => Role, session => Session, turns => 0, file => File, nudged => false},
    case give(Prompt, Data#{step := Step}) of
        {ok, Given} ->
            _ = event(Data, #{event => step, role => Role, session => Session}),
            {ok, Given};
        {error, Reason} ->
            {error, Reason}
    end.

%% Sends to the session of the current step, counting its turns first.
give(Prompt, #{step := #{session := Session} = Step} = Data) ->
    case shikisha:info(Session) of
        #{turns := Turns} ->
            case shikisha:send(Session, Prompt) of
                ok -> {ok, Data#{step := Step#{turns := Turns}}};
                {error, Reason} -> {error, Reason}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

read(File, Data) ->
    case shikisha_flow_file:read(File) of
        {ok, Bin} ->
            _ = event(Data, #{
                event => written,
                file => filename:basename(File),
                sha256 => shikisha_flow_file:sha256(Bin),
                bytes => byte_size(Bin)
            }),
            {ok, Bin};
        {error, Reason} ->
            {error, Reason}
    end.

close(#{sessions := Sessions} = Data) ->
    _ = [shikisha:stop_session(Session) || Session <- maps:values(Sessions)],
    Data#{sessions := #{}, step := none}.

file(#{dir := Dir, round := Round}, Kind) ->
    shikisha_flow_file:path(
        Dir, iolist_to_binary([atom_to_binary(Kind), $-, integer_to_binary(Round), ~".md"])
    ).

event(#{dir := Dir, id := Id}, Event) ->
    shikisha_flow_file:event(Dir, Event#{flow => Id}).

text(Reason) when is_atom(Reason) -> Reason;
text(Reason) -> iolist_to_binary(io_lib:format("~0p", [Reason])).

notify(#{id := Id}) ->
    _ = [Watcher ! {shikisha_flow, Id, changed} || Watcher <- pg:get_members(shikisha, watchers)],
    ok.

described(State, #{id := Id, round := Round, reason := Reason, cwd := Cwd, dir := Dir} = Data) ->
    #{agents := #{author := Author, reviewer := Reviewer}, sessions := Sessions, from := From} =
        Data,
    #{
        id => Id,
        state => State,
        round => Round,
        reason => Reason,
        cwd => Cwd,
        dir => Dir,
        author => Author,
        reviewer => Reviewer,
        sessions => Sessions,
        from => From
    }.
