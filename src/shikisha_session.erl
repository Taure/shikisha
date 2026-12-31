-module(shikisha_session).
-behaviour(gen_statem).

-include_lib("kernel/include/logger.hrl").

-export([start_link/1, request/2, over/3]).
-export([init/1, callback_mode/0, handle_event/4, terminate/3, code_change/4]).

-type id() :: pos_integer().
-type state() :: idle | working | awaiting_permission | exited.
-type opts() :: #{
    id := id(),
    cwd := binary(),
    command := [string()],
    agent => shikisha_driver:agent(),
    prompt => binary(),
    model => binary(),
    mode => binary(),
    args => [string()],
    session_id => binary() | undefined,
    title => binary(),
    turns => non_neg_integer(),
    cost => number(),
    tokens => non_neg_integer(),
    owner => shikisha_flow:id(),
    conductor => shikisha_flow:id(),
    inputs => binary(),
    quota => true,
    restored => boolean()
}.
-type info() :: #{
    id := id(),
    agent := shikisha_driver:agent(),
    state := state(),
    since := integer(),
    cwd := binary(),
    model := binary(),
    mode := binary(),
    title := binary(),
    session_id := binary() | undefined,
    os_pid := non_neg_integer() | undefined,
    pending := [shikisha_proto:permission()],
    turns := non_neg_integer(),
    cost := number(),
    usage := limit() | undefined,
    restarts := non_neg_integer(),
    held := boolean(),
    seen := boolean(),
    handoff := boolean(),
    budget := spent() | none,
    ended := ended(),
    owner := shikisha_flow:id() | none,
    conductor := shikisha_flow:id() | none,
    tokens := non_neg_integer()
}.
%% How the last prompt ended: it ran, or it was dropped before it ran, as
%% when the agent would not take the model or mode picked.
-type ended() :: none | ran | dropped | quota.
%% How much of each budget that is set was spent since it was renewed.
-type spent() :: #{
    turns := {integer(), pos_integer()} | none, usd := {number(), pos_integer()} | none
}.
%% A limit as it is shown: with the seconds left until its window starts
%% over, by the daemon's clock.
-type limit() :: #{
    window := binary(),
    used := number(),
    resets := integer() | undefined,
    left := integer() | undefined
}.
%% A budget from the environment, in whole dollars and in turns.
-type budget() :: #{usd := pos_integer() | none, turns := pos_integer() | none}.
-type request() ::
    info
    | log
    | {log, non_neg_integer()}
    | {send, binary()}
    | {allow, binary()}
    | {answer, binary(), map()}
    | {deny, binary(), binary()}
    | {mode, binary()}
    | {title, binary()}
    | renew
    | fresh
    | interrupt
    | entry.

%% The lines from `from` on, the oldest first, and the number of the oldest
%% line the session still keeps. A line keeps its number for good: the first
%% line a session writes is line 0.
-type tail() :: #{
    first := non_neg_integer(), from := non_neg_integer(), lines := [shikisha_screen:entry()]
}.

-export_type([id/0, state/0, opts/0, info/0, request/0, tail/0]).

-define(MAX_RESTARTS, 3).
%% A log keeps at most this many lines as they show with the details hidden,
%% this many entries in all, and this many bytes of text. It is cut back to
%% them when it holds twice as much.
-define(LOG_KEEP, 10000).
-define(LOG_ENTRIES, 30000).
-define(LOG_BYTES, (4 bsl 20)).
-define(LINE_BYTES, 65536).
-define(BUFFER_BYTES, (16 bsl 20)).
%% How long new lines wait before they are written to the session's file.
-define(SAVE_AFTER, 1000).
%% What a session is asked when it starts over, and how much of the answer
%% the new conversation is given.
-define(HANDOFF, <<
    "Write a handoff for a new session that takes this work over from here, with none of "
    "this conversation. Give the goal, what is done, what is left, what was tried and did "
    "not work, and what the next session must know: files, commands, decisions. Write it "
    "to that session, as its first message, and reply with the handoff only."
>>).
-define(HANDOFF_BYTES, 65536).

-spec start_link(opts()) -> gen_statem:start_ret().
start_link(Opts) ->
    gen_statem:start_link(?MODULE, Opts, []).

%% No spec: what comes back depends on the request (`info()` for `info`, the
%% lines for `log`, otherwise `ok` or `{error, atom()}`), so each caller says
%% what it expects.
request(Pid, Request) ->
    gen_statem:call(Pid, Request).

callback_mode() ->
    [handle_event_function, state_enter].

init(#{id := Id, cwd := Cwd, command := Command} = Opts) ->
    process_flag(trap_exit, true),
    ok = pg:join(shikisha, sessions, self()),
    Cost = maps:get(cost, Opts, 0),
    Agent = maps:get(agent, Opts, claude),
    Data = open(
        kept(Opts, #{
            id => Id,
            cwd => Cwd,
            command => Command,
            agent => Agent,
            driver => shikisha_driver:module(Agent),
            dstate => none,
            args => maps:get(args, Opts, []),
            model => maps:get(model, Opts, ~""),
            chosen => maps:get(model, Opts, ~""),
            mode => maps:get(mode, Opts, ~""),
            wanted => maps:get(mode, Opts, undefined),
            title => maps:get(title, Opts, ~""),
            session_id => maps:get(session_id, Opts, undefined),
            port => undefined,
            os_pid => undefined,
            buffer => [],
            pending => [],
            log => [],
            lines => 0,
            shown => 0,
            bytes => 0,
            first => 0,
            turns => maps:get(turns, Opts, 0),
            tokens => maps:get(tokens, Opts, 0),
            cost => Cost,
            spent => Cost,
            mark => {maps:get(turns, Opts, 0), Cost},
            held => false,
            usage => undefined,
            restarts => 0,
            since => erlang:monotonic_time(second),
            history => history(Opts),
            stored => none,
            saving => false,
            seen => true,
            handoff => none,
            ended => initial_ended(Opts),
            owner => maps:get(owner, Opts, none),
            conductor => maps:get(conductor, Opts, none),
            inputs => maps:get(inputs, Opts, none)
        })
    ),
    case maps:get(prompt, Opts, ~"") of
        ~"" -> {ok, idle, keep(restored(Data))};
        Prompt -> {ok, working, keep(prompt(Prompt, Data))}
    end.

%% Only a daemon keeps the log of a session on disk, and only of one it saves.
history(#{args := [_ | _]}) -> undefined;
history(#{id := Id}) -> shikisha_fleet:history(Id).

%% A session the daemon saved before it stopped starts with the lines it
%% wrote then, under the numbers they had. The file is written anew from them
%% on the first save, and so is the file of a new one.
kept(#{restored := true}, #{history := File} = Data) when is_binary(File) ->
    {First, Entries} = shikisha_history:load(File),
    add(Entries, Data#{first := First});
kept(_Opts, Data) ->
    Data.

initial_ended(#{quota := true}) -> quota;
initial_ended(_Opts) -> none.

%% A session the daemon saved before it stopped starts with the id `claude`
%% gave it, and `open/1` resumes that one.
restored(#{session_id := Session} = Data) when is_binary(Session) ->
    note([{[yellow], ~"! resumed after the daemon restarted"}], Data);
restored(Data) ->
    Data.

%% A turn that ends is unread until a console shows the session's log.
handle_event(enter, Old, State, Data) ->
    notify(Data),
    Seen = maps:get(seen, Data) andalso not (State =:= idle andalso Old =/= idle),
    {keep_state, Data#{since := erlang:monotonic_time(second), seen := Seen}};
handle_event(info, {Port, {data, {noeol, Chunk}}}, _State, #{port := Port} = Data) ->
    #{buffer := Buffer} = Data,
    {keep_state, Data#{buffer := held(Buffer, Chunk)}};
handle_event(
    info, {Port, {data, {eol, _Chunk}}}, _State, #{port := Port, buffer := dropped} = Data
) ->
    Line = {[yellow], ~"! a line too long to read was left out"},
    {keep_state, note([Line], Data#{buffer := []})};
handle_event(info, {Port, {data, {eol, Chunk}}}, State, #{port := Port} = Data) ->
    #{buffer := Buffer} = Data,
    #{driver := Driver, dstate := DState} = Data,
    Line = iolist_to_binary([Buffer, Chunk]),
    notify(Data),
    stepped(Driver:decode(Line, DState), State, Data#{buffer := []});
handle_event(info, {Port, {exit_status, Status}}, _State, #{port := Port} = Data) ->
    exited(Status, Data);
%% A port that closed without a status, as it does when the CLI no longer
%% reads what is written to it. The CLI may still run, and is of no use.
%% It is not asked to leave: one that stayed would run beside the next.
handle_event(info, {'EXIT', Port, _Reason}, _State, #{port := Port, os_pid := OsPid} = Data) ->
    ok = shikisha_reap:kill(OsPid),
    exited(closed, Data);
handle_event(info, save, _State, Data) ->
    {keep_state, saved(Data#{saving := false})};
handle_event(info, _Other, _State, _Data) ->
    keep_state_and_data;
handle_event({call, From}, info, State, Data) ->
    {keep_state_and_data, [{reply, From, info(State, Data)}]};
%% The lines as a console shows them at first: a prompt as any line, and
%% without what the tools gave back.
handle_event({call, From}, log, _State, #{log := Log}) ->
    Lines = [Line || Entry <- lists:reverse(Log), Line <- plain(Entry)],
    {keep_state_and_data, [{reply, From, Lines}]};
handle_event({call, From}, {log, Since}, _State, #{seen := false} = Data) ->
    Seen = Data#{seen := true},
    notify(Seen),
    {keep_state, Seen, [{reply, From, tail(Since, Seen)}]};
handle_event({call, From}, {log, Since}, _State, Data) ->
    {keep_state_and_data, [{reply, From, tail(Since, Data)}]};
handle_event({call, From}, entry, exited, _Data) ->
    {keep_state_and_data, [{reply, From, none}]};
handle_event({call, From}, entry, _State, #{args := [_ | _]}) ->
    {keep_state_and_data, [{reply, From, none}]};
handle_event({call, From}, entry, _State, Data) ->
    {keep_state_and_data, [{reply, From, entry(Data)}]};
handle_event({call, From}, _Request, exited, _Data) ->
    {keep_state_and_data, [{reply, From, {error, exited}}]};
handle_event({call, From}, {send, _Text}, _State, #{held := true}) ->
    {keep_state_and_data, [{reply, From, {error, over_budget}}]};
handle_event({call, From}, {send, _Text}, _State, #{handoff := Parts}) when is_list(Parts) ->
    {keep_state_and_data, [{reply, From, {error, handing_over}}]};
handle_event({call, From}, {send, Text}, State, Data) ->
    case {shikisha_proto:valid(Text), State} of
        {false, _} -> {keep_state_and_data, [{reply, From, {error, invalid_text}}]};
        {true, idle} -> {next_state, working, keep(prompt(Text, Data)), [{reply, From, ok}]};
        {true, _} -> {keep_state, keep(prompt(Text, Data)), [{reply, From, ok}]}
    end;
%% An answer names the request it is for, and only the oldest one can be
%% answered: what is allowed is what the caller was shown.
handle_event(
    {call, From},
    {allow, Id},
    awaiting_permission,
    #{pending := [#{id := Id} = Request | _], driver := Driver, dstate := DState} = Data
) ->
    answered({[green], ~"  ⎿ allowed"}, From, driven(Driver:allow(Request, DState), Data));
handle_event(
    {call, From},
    {deny, Id, Message},
    awaiting_permission,
    #{pending := [#{id := Id} = Request | _], driver := Driver, dstate := DState} = Data
) ->
    case shikisha_proto:valid(Message) of
        true ->
            Denied = driven(Driver:deny(Request, Message, DState), Data),
            answered({[red], ~"  ⎿ denied"}, From, Denied);
        false ->
            {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
%% An answer to questions is an allow of the request that asked them, with
%% the operator's answers put in its input and nothing else changed.
handle_event(
    {call, From},
    {answer, Id, Answers},
    awaiting_permission,
    #{pending := [#{id := Id, tool := Tool, input := Input} = Request | _]} = Data
) ->
    #{driver := Driver, dstate := DState} = Data,
    case shikisha_proto:answered(Tool, Input, Answers) of
        {ok, Answered} ->
            Allowed = driven(Driver:allow(Request#{input := Answered}, DState), Data),
            answered({[green], ~"  ⎿ answered"}, From, Allowed);
        error ->
            {keep_state_and_data, [{reply, From, {error, not_answers}}]}
    end;
handle_event({call, From}, {answer, _Other, _Answers}, awaiting_permission, _Data) ->
    {keep_state_and_data, [{reply, From, {error, another_request}}]};
handle_event({call, From}, {allow, _Other}, awaiting_permission, _Data) ->
    {keep_state_and_data, [{reply, From, {error, another_request}}]};
handle_event({call, From}, {deny, _Other, _Message}, awaiting_permission, _Data) ->
    {keep_state_and_data, [{reply, From, {error, another_request}}]};
handle_event({call, From}, renew, _State, #{held := true, turns := Turns, cost := Cost} = Data) ->
    Renewed = note([{[yellow], ~"· budget renewed"}], Data#{held := false, mark := {Turns, Cost}}),
    {keep_state, Renewed, [{reply, From, ok}]};
handle_event({call, From}, renew, _State, _Data) ->
    {keep_state_and_data, [{reply, From, {error, not_held}}]};
%% Starting over asks the agent for a handoff, and the turn that writes it
%% is let run whatever the budget says. The new conversation starts when it
%% ends.
handle_event({call, From}, fresh, idle, Data) ->
    Asked = prompt(?HANDOFF, Data#{handoff := []}),
    {next_state, working, keep(Asked), [{reply, From, ok}]};
handle_event({call, From}, fresh, _State, _Data) ->
    {keep_state_and_data, [{reply, From, {error, busy}}]};
handle_event({call, From}, {title, Text}, _State, Data) ->
    case titled(Text) of
        {ok, Title} ->
            Titled = keep(Data#{title := Title}),
            ok = notify(Titled),
            {keep_state, Titled, [{reply, From, ok}]};
        error ->
            {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
handle_event({call, From}, {mode, Mode}, _State, #{driver := Driver, dstate := DState} = Data) ->
    #{agent := Agent} = Data,
    case lists:member(Mode, Driver:modes(Agent)) of
        true ->
            Asked = driven(Driver:mode(Mode, DState), Data),
            {keep_state, keep(Asked#{wanted := Mode}), [{reply, From, ok}]};
        false ->
            {keep_state_and_data, [{reply, From, {error, invalid_mode}}]}
    end;
handle_event({call, From}, interrupt, State, #{driver := Driver, dstate := DState} = Data) when
    State =/= idle
->
    ok = shikisha_reap:dropped(maps:get(os_pid, Data)),
    {next_state, Next, Interrupted} = stepped(Driver:interrupt(DState), State, given_up(Data)),
    {next_state, Next, Interrupted, [{reply, From, ok}]};
handle_event({call, From}, interrupt, idle, _Data) ->
    {keep_state_and_data, [{reply, From, {error, idle}}]};
handle_event({call, From}, _Request, _State, _Data) ->
    {keep_state_and_data, [{reply, From, {error, nothing_pending}}]}.

%% The CLI is stopped before the log is written: a slow disk does not leave
%% it running.
terminate(_Reason, _State, #{port := Port, os_pid := OsPid} = Data) when is_port(Port) ->
    ok = shikisha_reap:stop(OsPid),
    try
        port_close(Port)
    catch
        error:badarg -> ok
    end,
    last(Data);
terminate(_Reason, _State, Data) ->
    last(Data).

last(Data) ->
    try saved(Data) of
        _ -> ok
    catch
        _:_ -> ok
    end.

%% Called by `shikisha_reload` with the session held still. A build that
%% changes what `Data` holds carries the old shape over here.
code_change(_Vsn, State, Data, _Extra) ->
    {ok, State,
        given(
            counted(
                owned(
                    ended(
                        chose(
                            handing(
                                attended(
                                    budgeted(
                                        limited(stored(State, measured(numbered(driven(Data)))))
                                    )
                                )
                            )
                        )
                    )
                )
            )
        )}.

%% A session from before a flow could own one, or be told it conducts, is
%% neither.
owned(#{owner := _} = Data) -> Data;
owned(Data) -> Data#{owner => none, conductor => none}.

%% A session from before a flow gave its sessions a directory to read has
%% none.
given(#{inputs := _} = Data) -> Data;
given(Data) -> Data#{inputs => none}.

%% A session from before tokens were counted has taken none.
counted(#{tokens := _} = Data) -> Data;
counted(Data) -> Data#{tokens => 0}.

%% A session from before it said how its last prompt ended says nothing.
ended(#{ended := _} = Data) -> Data;
ended(Data) -> Data#{ended => none}.

%% A session from before a model was kept apart from the one shown asks for
%% the one shown, as it did.
chose(#{chosen := _} = Data) -> Data;
chose(Data) -> Data#{chosen => ~""}.

%% A session from before it could start over has no handoff asked.
handing(#{handoff := _} = Data) -> Data;
handing(Data) -> Data#{handoff => none}.

%% A session from before turns were read or unread counts as read.
attended(#{seen := _} = Data) -> Data;
attended(Data) -> Data#{seen => true}.

%% A session from before the window of a limit was kept knows its use alone.
limited(#{usage := Used} = Data) when is_number(Used) ->
    Data#{usage := #{window => <<>>, used => Used, resets => undefined}};
limited(Data) ->
    Data.

%% A session from before there was a budget counts from now.
budgeted(#{held := _} = Data) ->
    Data;
budgeted(Data) ->
    Data#{mark => {maps:get(turns, Data, 0), maps:get(cost, Data, 0)}, held => false}.

driven(#{agent := _, driver := Driver, dstate := DState} = Data) ->
    Data#{dstate := Driver:code_change(DState)};
%% A session from before there were other agents runs `claude`.
driven(#{driver := _} = Data) ->
    driven(Data#{agent => claude});
%% And one from before there were drivers, whose driver keeps nothing
%% between lines.
driven(Data) ->
    driven(Data#{driver => shikisha_driver:module(claude), dstate => none}).

%% A session from before its log was kept on disk writes it there from now
%% on, unless it has exited for good.
stored(_State, #{history := _} = Data) ->
    Data;
stored(exited, Data) ->
    Data#{history => undefined, stored => none, saving => false};
stored(_State, Data) ->
    later(Data#{history => history(Data), stored => none, saving => false}).

%% A session from before lines had numbers counts from the oldest it keeps.
numbered(#{first := _} = Data) -> Data;
numbered(Data) -> Data#{first => 0}.

%% And one from before the log was weighed is weighed now, and its lines that
%% show with the details hidden counted.
measured(#{log := Log} = Data) when not is_map_key(bytes, Data) ->
    measured(Data#{bytes => lists:sum([bytes(Line) || Line <- Log])});
measured(#{log := Log} = Data) when not is_map_key(shown, Data) ->
    Data#{shown => shown(Log)};
measured(Data) ->
    Data.

%% A console that has the lines up to `Since` is sent the rest. One that asks
%% for lines the session no longer keeps, or for more than it wrote, gets all.
tail(Since, #{log := Log, lines := Count, first := First}) when
    Since >= First, Since =< First + Count
->
    #{
        first => First,
        from => Since,
        lines => lists:reverse(lists:sublist(Log, First + Count - Since))
    };
tail(_Since, #{log := Log, first := First}) ->
    #{first => First, from => First, lines => lists:reverse(Log)}.

%% One line of a CLI is held until its end, and not without limit: a line
%% longer than any message is left out when it ends.
held(dropped, _Chunk) ->
    dropped;
held(Buffer, Chunk) ->
    case iolist_size(Buffer) + byte_size(Chunk) > ?BUFFER_BYTES of
        true -> dropped;
        false -> [Buffer, Chunk]
    end.

%% What a driver made of a line: its lines are written, its state kept and
%% its events acted on in their order.
stepped({Events, Out, DState}, State, Data) ->
    events(Events, State, driven({Out, DState}, Data)).

events([], State, Data) ->
    {next_state, State, Data};
events([Event | Rest], State, Data) ->
    case event(Event, State, Data) of
        {next_state, Next, Changed} -> events(Rest, Next, Changed);
        {keep_state, Changed} -> events(Rest, State, Changed);
        keep_state_and_data -> events(Rest, State, Data)
    end.

event({init, Session, Model, Mode}, _State, Data) ->
    {keep_state, keep(moded(Mode, Data#{session_id := Session, model := Model}))};
event({mode, Mode}, _State, Data) ->
    {keep_state, keep(moded(Mode, Data))};
event({model, Model}, _State, Data) ->
    {keep_state, keep(Data#{model := Model})};
event({log, Lines}, _State, Data) ->
    {keep_state, add(Lines, handed(Lines, Data))};
event({permission, #{tool := Tool, summary := Summary} = Request, Detail}, _State, Data) ->
    #{pending := Pending} = Data,
    Line = [
        {[bold, yellow], ~"? permission: "},
        {[bold], binary:copy(Tool)},
        {[], <<" ", Summary/binary>>}
    ],
    Noted = add([Line], Data#{pending := Pending ++ [Request]}),
    {next_state, awaiting_permission, add(Detail, Noted)};
event({cancel, Id}, State, #{pending := Pending} = Data) ->
    case {State, [Request || #{id := Other} = Request <- Pending, Other =/= Id]} of
        {awaiting_permission, []} -> {next_state, working, Data#{pending := []}};
        {_, Rest} -> {keep_state, Data#{pending := Rest}}
    end;
event({result, Result}, _State, #{turns := Turns, spent := Spent} = Data) ->
    #{ok := Ok, cost := Cost, turns := Ran, queued := Queued, reason := Reason} = Result,
    Line =
        case Ok of
            true -> {[green], ~"✓ done"};
            false -> {[red], <<"✗ "/utf8, Reason/binary>>}
        end,
    Next =
        case Queued of
            0 -> idle;
            _ -> working
        end,
    Ended =
        case {Ok, maps:get(quota, Result, false), Ran} of
            {false, true, _} -> quota;
            {false, _, 0} -> dropped;
            _ -> ran
        end,
    Done = Data#{
        turns := Turns + Ran,
        cost := total(Spent, Cost),
        tokens := maps:get(tokens, Data) + maps:get(tokens, Result, 0),
        restarts := 0,
        pending := [],
        ended := Ended
    },
    turned({Ok, Next}, keep(held(note([Line], Done))));
event({usage, Used}, _State, Data) ->
    {keep_state, Data#{usage := Used}};
event({noise, Line}, _State, Data) ->
    {keep_state, note([{[yellow], <<"! ", Line/binary>>}], Data)};
event(ignore, _State, _Data) ->
    keep_state_and_data.

%% What the agent says while it writes a handoff is the handoff, as much of
%% it as is given to the new conversation.
handed(Lines, #{handoff := Parts} = Data) when is_list(Parts) ->
    case iolist_size(Parts) > ?HANDOFF_BYTES of
        true ->
            Data;
        false ->
            Said = [[Text || {_, Text} <- Line] ++ [$\n] || {said, Line} <- Lines],
            Data#{handoff := [Parts | Said]}
    end;
handed(_Lines, Data) ->
    Data.

%% A session that wrote its handoff starts over from it. One that did not,
%% or that has more to do, goes on as it was.
turned({true, idle}, #{handoff := Parts} = Data) when is_list(Parts) ->
    Handoff = string:trim(shikisha_proto:cut(iolist_to_binary(Parts), ?HANDOFF_BYTES)),
    case is_binary(Handoff) andalso Handoff =/= <<>> andalso shikisha_proto:valid(Handoff) of
        true -> started(Handoff, Data);
        false -> {next_state, idle, given_up(Data)}
    end;
turned({_Ok, Next}, Data) ->
    {next_state, Next, given_up(Data)}.

given_up(#{handoff := Parts} = Data) when is_list(Parts) ->
    note([{[yellow], ~"! no handoff, the conversation goes on"}], Data#{handoff := none});
given_up(Data) ->
    Data.

%% A new conversation in the same session: the CLI that held the old one is
%% stopped with what it started, and the budget counts from here.
started(Handoff, #{port := Port, os_pid := OsPid, turns := Turns, cost := Cost} = Data) ->
    ok = shikisha_reap:stop(OsPid),
    try
        port_close(Port)
    catch
        error:badarg -> ok
    end,
    New = Data#{
        session_id := undefined,
        restarts := 0,
        pending := [],
        spent := Cost,
        mark := {Turns, Cost},
        held := false,
        handoff := none
    },
    Line = {[bold, yellow], ~"── a new conversation, from the handoff ──"},
    {next_state, working, keep(prompt(Handoff, note([Line], open(New))))}.

%% The budget is looked at when a turn ends, never during one: the CLI gives
%% its turns and cost only then. A session over it takes no message until the
%% operator renews it, which counts from there.
held(#{held := true} = Data) ->
    Data;
held(#{turns := Turns, cost := Cost, mark := {Since, From}} = Data) ->
    case over(Turns - Since, Cost - From, budget()) of
        true ->
            Line = format("! budget spent: ~b turns and $~.2f since it was last renewed", [
                Turns - Since, float(Cost - From)
            ]),
            note([{[bold, yellow], Line}], Data#{held := true});
        false ->
            Data
    end.

-spec over(integer(), number(), budget()) -> boolean().
over(Turns, _Cost, #{turns := Most}) when is_integer(Most), Turns >= Most -> true;
over(_Turns, Cost, #{usd := Most}) when is_integer(Most), Cost >= Most -> true;
over(_Turns, _Cost, _Budget) -> false.

budget() ->
    #{
        usd => application:get_env(shikisha, budget_usd, none),
        turns => application:get_env(shikisha, budget_turns, none)
    }.

format(Format, Args) ->
    iolist_to_binary(io_lib:format(Format, Args)).

%% A sum that is no amount of money is not shown: the cost stays what it was.
total(Spent, Cost) ->
    Sum = Spent + Cost,
    case shikisha_proto:cost(Sum) of
        Sum -> Sum;
        _ -> Spent
    end.

%% The mode shown is the one the CLI reports, which also changes without the
%% operator, for instance when a plan is accepted. A restart goes back to the
%% reported mode only for a driver that follows it and when it is one an
%% operator may pick. For any other driver it goes back to what the operator
%% picked: an agent does not loosen its own mode for good.
moded(Mode, #{mode := Mode} = Data) ->
    Data;
moded(~"", Data) ->
    Data;
moded(Mode, #{mode := ~""} = Data) ->
    followed(Data#{mode := Mode});
moded(Mode, Data) ->
    note([{[yellow], <<"· mode "/utf8, Mode/binary>>}], followed(Data#{mode := Mode})).

followed(#{mode := Mode, driver := Driver, agent := Agent} = Data) ->
    case Driver:follows() andalso lists:member(Mode, Driver:modes(Agent)) of
        true -> Data#{wanted := Mode};
        false -> Data
    end.

answered(Line, From, #{pending := [_ | Rest]} = Data) ->
    Next =
        case Rest of
            [] -> working;
            _ -> awaiting_permission
        end,
    {next_state, Next, note([Line], Data#{pending := Rest}), [{reply, From, ok}]}.

exited(Status, #{session_id := Session, restarts := Restarts, id := Id} = Data) when
    Status =/= 0, is_binary(Session), Restarts < ?MAX_RESTARTS
->
    ?LOG_WARNING(#{msg => session_resumed, id => Id, status => Status, restarts => Restarts + 1}),
    Line = <<"! ", (left(Status, Data))/binary, ", resumed">>,
    #{cost := Cost} = Data,
    Resumed = open(Data#{restarts := Restarts + 1, pending := [], spent := Cost, handoff := none}),
    {next_state, idle, note([{[yellow], Line}], Resumed)};
exited(Status, #{id := Id} = Data) ->
    ?LOG_NOTICE(#{msg => session_exited, id => Id, status => Status}),
    ok = shikisha_fleet:forget(Id),
    ok = unkept(Data),
    Line = <<"! ", (left(Status, Data))/binary>>,
    Closed = Data#{port := undefined, os_pid := undefined, pending := [], history := undefined},
    {next_state, exited, note([{[red], Line}], Closed)}.

left(closed, #{agent := Agent}) ->
    <<(atom_to_binary(Agent))/binary, " closed its input">>;
left(Status, #{agent := Agent}) ->
    iolist_to_binary(io_lib:format("~s exited with status ~b", [Agent, Status])).

open(#{cwd := Cwd, command := Command, driver := Driver} = Data) ->
    Start = start(Data),
    {Executable, Args, Stderr} = spawned(Driver:stderr(), Command ++ Driver:args(Start)),
    Port = open_port({spawn_executable, Executable}, [
        {args, Args},
        {cd, Cwd},
        {line, ?LINE_BYTES},
        binary,
        exit_status,
        hide
        | Stderr
    ]),
    OsPid =
        case erlang:port_info(Port, os_pid) of
            {os_pid, Pid} -> Pid;
            undefined -> undefined
        end,
    driven(Driver:open(Start), Data#{port := Port, os_pid := OsPid, buffer := []}).

%% What a CLI writes to stderr is read with its output or goes nowhere. Left
%% alone it would go where the daemon's own goes, which is the terminal of
%% whoever started the daemon in one. The shell only closes it: the command
%% is the shell's arguments and never part of its script.
spawned(mixed, [Executable | Args]) ->
    {Executable, Args, [stderr_to_stdout]};
spawned(apart, Command) ->
    {"/bin/sh", ["-c", "exec \"$0\" \"$@\" 2>/dev/null" | Command], []}.

%% The model a session reports may be a name of the agent rather than one it
%% can be given, so only one the operator may pick is asked for again. The
%% one picked is asked for whatever the agent opened on last time.
start(
    #{
        agent := Agent,
        cwd := Cwd,
        session_id := Session,
        wanted := Wanted,
        args := Args,
        conductor := Conductor,
        inputs := Inputs
    } = Data
) ->
    #{
        cwd => Cwd,
        session_id => Session,
        model => shikisha_driver:model(Agent, asked(Data)),
        mode => Wanted,
        args => Args,
        mcp => shikisha_mcp:servers(Conductor, Agent),
        box => shikisha_sandbox:box(Agent, Cwd, Conductor, Inputs)
    }.

%% A title is one line of text, the first of what was given.
titled(Text) ->
    case shikisha_proto:valid(Text) of
        true ->
            [First | _] = binary:split(Text, ~"\n"),
            case string:trim(First) of
                Title when is_binary(Title), Title =/= <<>> -> {ok, shikisha_store:short(Title)};
                _ -> error
            end;
        false ->
            error
    end.

prompt(Text, #{ended := quota} = Data) ->
    prompt(Text, Data#{ended := none});
prompt(Text, #{title := Title, driver := Driver, dstate := DState} = Data) ->
    Sent = driven(Driver:user(Text, DState), Data),
    [First | _] = Lines = binary:split(Text, ~"\n", [global]),
    Titled =
        case Title of
            ~"" -> Sent#{title := First};
            _ -> Sent
        end,
    add([{prompt, [{[bold, cyan], ~"> "}, {[bold], Line}]} || Line <- Lines], Titled).

plain({prompt, Line}) -> [Line];
plain({said, Line}) -> [Line];
plain({detail, _Line}) -> [];
plain(Line) -> [Line].

driven({Out, DState}, Data) ->
    write(Out, Data),
    Data#{dstate := DState}.

write(Json, #{port := Port}) ->
    try
        true = port_command(Port, Json),
        ok
    catch
        error:badarg -> ok
    end.

note(Spans, Data) ->
    add([[Span] || Span <- Spans], Data).

add(Lines, Data) ->
    added(Lines, later(Data)).

added(Lines, #{log := Log, lines := Count, shown := Shown, bytes := Bytes, first := First} = Data) ->
    notify(Data),
    Capped = [capped(Line) || Line <- Lines],
    Added = lists:reverse(Capped, Log),
    Total = Count + length(Capped),
    Seen = Shown + shown(Capped),
    Weight = Bytes + lists:sum([bytes(Line) || Line <- Capped]),
    case Seen > 2 * ?LOG_KEEP orelse Total > 2 * ?LOG_ENTRIES orelse Weight > 2 * ?LOG_BYTES of
        true ->
            {Kept, {Left, Visible, Held}} = newest(Added, {0, 0, 0}, []),
            Data#{
                log := Kept,
                lines := Left,
                shown := Visible,
                bytes := Held,
                first := First + Total - Left
            };
        false ->
            Data#{log := Added, lines := Total, shown := Seen, bytes := Weight}
    end.

%% The newest entries that fit in ?LOG_KEEP lines shown, ?LOG_ENTRIES entries
%% and ?LOG_BYTES, and at least one.
newest([Line | Older], {Count, Visible, Bytes} = Sums, Kept) ->
    Next = {Count + 1, Visible + shown([Line]), Bytes + bytes(Line)},
    case Count =:= 0 orelse fits(Next) of
        true -> newest(Older, Next, [Line | Kept]);
        false -> {lists:reverse(Kept), Sums}
    end;
newest([], Sums, Kept) ->
    {lists:reverse(Kept), Sums}.

fits({Count, Visible, Bytes}) ->
    Count =< ?LOG_ENTRIES andalso Visible =< ?LOG_KEEP andalso Bytes =< ?LOG_BYTES.

%% A line of the log is at most ?LINE_BYTES of text, copied out of whatever
%% it was cut from, whichever driver made it.
capped({Kind, Line}) -> {Kind, capped(Line)};
capped(Line) -> [{Style, capped_text(Text)} || {Style, Text} <- Line].

capped_text(Text) when byte_size(Text) > ?LINE_BYTES ->
    <<(shikisha_proto:cut(Text, ?LINE_BYTES))/binary, "…"/utf8>>;
capped_text(Text) ->
    binary:copy(Text).

shown(Lines) ->
    length([Line || Line <- Lines, not detail(Line)]).

detail({detail, _Line}) -> true;
detail(_Entry) -> false.

-spec bytes(shikisha_screen:entry()) -> non_neg_integer().
bytes({_Kind, Line}) -> bytes(Line);
bytes(Line) -> lists:sum([byte_size(Text) || {_Style, Text} <- Line]).

%% New lines are written a moment after they came, with whatever came with
%% them.
later(#{history := File, saving := false} = Data) when is_binary(File) ->
    _ = erlang:send_after(?SAVE_AFTER, self(), save),
    Data#{saving := true};
later(Data) ->
    Data.

%% `stored` says what the file holds: the lines up to `Upto` of the log as it
%% was when its oldest line was `First`, in `Size` bytes. What came after them
%% is added to it. When the log dropped older lines since, the file is too
%% full, or it is not known to hold what it should, it is written anew.
saved(#{history := File} = Data) when is_binary(File) ->
    #{log := Log, first := First, lines := Count, stored := Stored, id := Id} = Data,
    Appended =
        case Stored of
            {First, Upto, Size} ->
                shikisha_history:append(File, Size, newer(Log, First + Count - Upto));
            _ ->
                full
        end,
    Result =
        case Appended of
            full -> shikisha_history:save(File, First, newer(Log, Count));
            _ -> Appended
        end,
    case Result of
        {ok, Bytes} ->
            Data#{stored := {First, First + Count, Bytes}};
        {error, Reason} ->
            ?LOG_WARNING(#{msg => log_not_saved, id => Id, reason => Reason}),
            Data#{stored := none}
    end;
saved(Data) ->
    Data.

newer(Log, New) ->
    lists:reverse(lists:sublist(Log, New)).

unkept(#{history := File}) when is_binary(File) ->
    shikisha_history:delete(File);
unkept(_Data) ->
    ok.

notify(#{id := Id}) ->
    _ = [Watcher ! {shikisha, Id, changed} || Watcher <- pg:get_members(shikisha, watchers)],
    ok.

%% What the daemon saves, so that a later daemon can resume this session. One
%% that was started with extra arguments is not saved: they are not in the
%% file, and without them it would come back as another session.
keep(#{args := [_ | _]} = Data) ->
    Data;
keep(Data) ->
    ok = shikisha_fleet:keep(entry(Data)),
    Data.

entry(#{id := Id, cwd := Cwd, session_id := Session} = Data) ->
    #{agent := Agent, wanted := Wanted, title := Title, turns := Turns, cost := Cost} = Data,
    #{tokens := Tokens} = Data,
    Entry = #{
        id => Id,
        agent => Agent,
        cwd => Cwd,
        session_id => Session,
        model => asked(Data),
        mode => picked(Wanted),
        title => Title,
        turns => Turns,
        cost => Cost,
        tokens => Tokens
    },
    maps:merge(
        Entry,
        maps:merge(
            maps:merge(
                #{
                    Key => Flow
                 || Key := Flow <- maps:with([owner, conductor], Data), is_integer(Flow)
                },
                #{inputs => Inputs || inputs := Inputs <- Data, is_binary(Inputs)}
            ),
            quota(Data)
        )
    ).

quota(#{ended := quota}) -> #{quota => true};
quota(_Data) -> #{}.

asked(#{chosen := Chosen}) when Chosen =/= ~"" -> Chosen;
asked(#{model := Model}) -> Model.

picked(undefined) -> ~"";
picked(Mode) -> Mode.

info(State, Data) ->
    Shown = maps:with(
        [
            id,
            agent,
            since,
            cwd,
            model,
            mode,
            title,
            session_id,
            os_pid,
            pending,
            turns,
            cost,
            usage,
            restarts,
            held,
            seen,
            ended,
            owner,
            conductor,
            tokens
        ],
        Data
    ),
    Shown#{
        state => State,
        handoff => is_list(maps:get(handoff, Data)),
        usage => remaining(maps:get(usage, Data)),
        budget => spent(Data, budget())
    }.

remaining(#{resets := At} = Usage) when is_integer(At) ->
    Usage#{left => max(0, At - os:system_time(second))};
remaining(#{} = Usage) ->
    Usage#{left => undefined};
remaining(undefined) ->
    undefined.

spent(_Data, #{turns := none, usd := none}) ->
    none;
spent(#{turns := Turns, cost := Cost, mark := {Since, From}}, #{turns := MostTurns, usd := MostUsd}) ->
    #{turns => against(Turns - Since, MostTurns), usd => against(Cost - From, MostUsd)}.

against(_Spent, none) -> none;
against(Spent, Most) -> {Spent, Most}.
