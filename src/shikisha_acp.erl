-module(shikisha_acp).
-behaviour(shikisha_driver).

%% An agent that speaks the Agent Client Protocol: JSON-RPC 2.0 over stdio,
%% one message a line. OpenCode (`opencode acp`) and Mistral Vibe
%% (`vibe-acp`) are such agents.
%%
%% The agent answers `initialize` and then a call that opens the session
%% before it takes a prompt, and it takes one prompt at a time, so prompts
%% wait here until it is ready for them. Its answer streams in chunks, which
%% are held until the message is whole.

-export([
    modes/1,
    follows/0,
    args/1,
    stderr/0,
    open/1,
    decode/2,
    user/2,
    allow/2,
    deny/3,
    interrupt/1,
    mode/2
]).
-export([code_change/1]).

-define(PROTOCOL, 1).
-define(ASKED_MAX, 64).
-define(KEY_BYTES, 256).
-define(TOOLS_MAX, 256).
-define(TEXT_BYTES, (256 bsl 10)).
-define(OUT_MAX, (1 bsl 20)).
-define(ASKING, [~"accept-edits", ~"ask", ~"smart-approve"]).
-define(NOT_FOUND, -32002).
-define(NO_METHOD, -32601).
-define(QUOTA_CODE, -31001).
-define(QUOTA_REASON, ~"usage_limit").
-define(QUOTA_VETO, [
    ~B"\b401\b",
    ~B"\b403\b",
    ~B"\boauth\b",
    ~B"\bapi key\b",
    ~B"\btoken refresh\b",
    ~B"\btimeout\b",
    ~B"\bconnection refused\b",
    ~B"\bdns\b",
    ~B"\bshikisha\b"
]).
-define(QUOTA_SIGN, [~B"\b429\b", ~B"\brate_limit_exceeded\b"]).
-define(QUOTA_NOUN, [~B"\b(quota|allowance|budget|credits?)\b"]).
-define(QUOTA_VERB, [~B"\b(exceeded|exhausted|reached|depleted)\b", ~B"\bout of\b"]).

-type call() ::
    initialize | {session, new | resume | load} | {mode, binary()} | {model, binary()} | prompt.
-type state() :: #{
    start := shikisha_driver:start(),
    next := integer(),
    calls := #{term() => call()},
    able := [resume | load] | undefined,
    session := binary() | undefined,
    name := binary(),
    queued := [binary()],
    busy := boolean(),
    asked := #{binary() => {term(), binary(), binary() | undefined}},
    tools := #{binary() => map()},
    last := binary() | none,
    text := iodata(),
    held := integer(),
    message := term(),
    cost := number(),
    base := number(),
    unmodelled := boolean()
}.
-type step() :: {[shikisha_proto:event()], iodata(), state()}.

-export_type([state/0]).

%% The modes of an agent are its own, and some of them answer requests by
%% themselves. An operator may pick those of an agent that are known to ask:
%% for Vibe the one it starts in, which approves edits of files, the one
%% that asks for everything, and `smart-approve`, where a model runs the
%% calls it holds safe, refuses the risky ones and asks for the rest, as
%% `auto` does for claude. Of OpenCode none is known yet.
-spec modes(shikisha_driver:agent()) -> [binary()].
modes(vibe) ->
    ?ASKING;
modes(_Agent) ->
    [].

%% An agent opens in a mode of its own and may move to another by itself.
%% Neither is a pick of the operator.
-spec follows() -> false.
follows() ->
    false.

-spec args(shikisha_driver:start()) -> [string()].
args(#{args := Args}) ->
    Args.

%% What an agent writes to stderr is its own log. Read with the output it
%% could cut a message in two, and then the answer to a call is lost.
-spec stderr() -> apart.
stderr() ->
    apart.

-spec open(shikisha_driver:start()) -> {iodata(), state()}.
open(Start) ->
    initialize(#{
        start => Start,
        next => 1,
        calls => #{},
        able => undefined,
        session => undefined,
        name => ~"",
        queued => [],
        busy => false,
        asked => #{},
        tools => #{},
        last => none,
        text => [],
        held => 0,
        message => undefined,
        cost => 0,
        base => 0,
        unmodelled => false
    }).

%% Whatever is logged, other than a call or what it gave back, comes
%% between a call and its outcome, so no call is the line above any more.
-spec decode(binary(), state()) -> step().
decode(Line, #{last := Last} = State) ->
    case decoded(Line, State) of
        {[_ | _] = Events, Out, #{last := Last} = Next} -> {Events, Out, Next#{last := none}};
        Step -> Step
    end.

decoded(Line, State) ->
    try json:decode(Line) of
        #{} = Json -> message(Json, State);
        _ -> {[{noise, Line}], [], State}
    catch
        error:_ -> {[{noise, shikisha_proto:noise(Line)}], [], State}
    end.

%% An agent whose session never opened is asked again from the step that
%% failed, so that the operator reads why not each time they try.
-spec user(binary(), state()) -> {iodata(), state()}.
user(Text, #{queued := Queued} = State) ->
    case State#{queued := Queued ++ [Text], last := none} of
        #{session := undefined, calls := Calls, able := undefined} = Shut when
            map_size(Calls) =:= 0
        ->
            initialize(Shut);
        #{session := undefined, calls := Calls} = Shut when map_size(Calls) =:= 0 ->
            {_Notes, Out, Asked} = entered(Shut),
            {Out, Asked};
        Waiting ->
            sent(Waiting)
    end.

%% Allowed for this once. The option that allows the same call from now on is
%% never picked: it would answer requests nobody was shown.
-spec allow(shikisha_proto:permission(), state()) -> {iodata(), state()}.
allow(#{id := Key}, #{asked := Asked} = State) ->
    case Asked of
        #{Key := {Id, Allow, _Reject}} -> {selected(Id, Allow), closed(Key, State)};
        #{} -> {[], State}
    end.

%% The protocol has no place for the reason, so the agent is not told it.
-spec deny(shikisha_proto:permission(), binary(), state()) -> {iodata(), state()}.
deny(#{id := Key}, _Message, #{asked := Asked} = State) ->
    case Asked of
        #{Key := {Id, _Allow, Reject}} -> {refused(Id, Reject), closed(Key, State)};
        #{} -> {[], State}
    end.

%% The answer is logged, so no call is the line above any more.
-spec closed(binary(), state()) -> state().
closed(Key, #{asked := Asked} = State) ->
    State#{asked := maps:remove(Key, Asked), last := none}.

%% The turn is cancelled first, then every request it still waits on, which
%% the protocol leaves to the client. They are open no longer.
-spec interrupt(state()) -> step().
%% No turn at work: the prompts that wait, for a session or for the mode
%% that was asked for, are what there is to stop.
interrupt(#{busy := false, queued := [_ | _]} = State) ->
    {[stopped(~"cancelled", State)], [], State#{queued := []}};
interrupt(#{session := Session, asked := Asked} = State) when is_binary(Session) ->
    Cancel = line(#{
        jsonrpc => ~"2.0", method => ~"session/cancel", params => #{sessionId => Session}
    }),
    Closed = [{cancel, Key} || <<Key/binary>> <- lists:sort(maps:keys(Asked))],
    Out = [Cancel | [cancelled(Id) || {Id, _, _} <- maps:values(Asked)]],
    {Closed, Out, State#{asked := #{}}};
interrupt(State) ->
    {[], [], State}.

%% Asked of the agent when it has a session, and kept for when it has one.
%% Nothing but a mode that asks is ever sent, whoever calls.
-spec mode(binary(), state()) -> {iodata(), state()}.
mode(Mode, #{session := Session, start := Start} = State) ->
    case {lists:member(Mode, ?ASKING), Session} of
        {false, _} ->
            {[], State};
        {true, undefined} ->
            {[], State#{start := Start#{mode := Mode}}};
        {true, _} ->
            Params = #{sessionId => Session, modeId => Mode},
            call({mode, Mode}, ~"session/set_mode", Params, State#{
                start := Start#{mode := Mode}
            })
    end.

%% A state from before `last` was kept has no call logged last.
-spec code_change(state() | map()) -> state().
code_change(#{} = State) ->
    lasted(State#{unmodelled => maps:get(unmodelled, State, false)}).

lasted(#{last := _} = State) -> State;
lasted(#{} = State) -> State#{last => none}.

initialize(State) ->
    call(
        initialize,
        ~"initialize",
        #{
            protocolVersion => ?PROTOCOL,
            clientCapabilities => #{},
            clientInfo => #{name => ~"shikisha", version => ~"1"}
        },
        State
    ).

call(Kind, Method, Params, #{next := Id, calls := Calls} = State) ->
    Line = line(#{jsonrpc => ~"2.0", id => Id, method => Method, params => Params}),
    {Line, State#{next := Id + 1, calls := Calls#{Id => Kind}}}.

%% A prompt waits for the mode and the model that were asked for: it is not
%% to run in a mode that asks less, nor on a model the operator did not pick.
%% A model the agent refused is asked for again before the next prompt.
sent(#{session := Session, busy := false, queued := [Text | Rest], calls := Calls} = State) when
    is_binary(Session)
->
    case [Call || {Kind, _} = Call <- maps:values(Calls), Kind =:= mode orelse Kind =:= model] of
        [] ->
            case State of
                #{unmodelled := true, start := #{model := Model}} when
                    is_binary(Model), Model =/= ~""
                ->
                    Params = #{sessionId => Session, configId => ~"model", value => Model},
                    call({model, Model}, ~"session/set_config_option", Params, State);
                #{} ->
                    Params = #{sessionId => Session, prompt => [#{type => text, text => Text}]},
                    call(prompt, ~"session/prompt", Params, State#{queued := Rest, busy := true})
            end;
        [_ | _] ->
            {[], State}
    end;
sent(State) ->
    {[], State}.

-spec message(map(), state()) -> step().
message(#{~"method" := Method} = Json, State) when is_binary(Method) ->
    Params =
        case Json of
            #{~"params" := #{} = Given} -> Given;
            #{} -> #{}
        end,
    case Json of
        #{~"id" := Id} -> request(Method, Id, Params, State);
        #{} -> notified(Method, Params, State)
    end;
message(#{~"id" := Id} = Json, #{calls := Calls} = State) when is_map_key(Id, Calls) ->
    #{Id := Kind} = Calls,
    Answered = State#{calls := maps:remove(Id, Calls)},
    case Json of
        #{~"result" := Result} -> result(Kind, Result, Answered);
        #{~"error" := Error} -> failed(Kind, Error, Answered);
        #{} -> failed(Kind, because(~"no result"), Answered)
    end;
message(#{}, State) ->
    {[], [], State}.

-spec result(call(), term(), state()) -> step().
result(initialize, #{~"protocolVersion" := ?PROTOCOL} = Result, State) ->
    entered(State#{able := able(Result), name := named(Result)});
result(initialize, _Result, State) ->
    failed(initialize, because(~"the agent speaks another version of the protocol"), State);
%% The session is open from here on, and not before: a prompt that came while
%% the agent took it up again has waited until now.
result({session, How}, Result, #{start := #{session_id := Kept}, name := Name} = State) ->
    Named =
        case {How, Result} of
            {new, #{~"sessionId" := Id}} -> Id;
            {new, _} -> undefined;
            {_Again, _} -> Kept
        end,
    case shikisha_store:opaque(Named) of
        true when is_binary(Named) ->
            Current = current(Result),
            {Asked, Moded} = wanted(Current, State#{session := Named}),
            {Picked, Modelled} = picked(Result, Moded),
            {Out, Sent} = sent(Modelled),
            {[{init, Named, shown(Result, Name), Current}], both(Asked, both(Picked, Out)), Sent};
        _ ->
            failed({session, new}, because(~"the agent named no session that can be kept"), State)
    end;
result({mode, Mode}, _Result, State) ->
    {Out, Sent} = sent(State),
    {[{mode, Mode}], Out, Sent};
result({model, Model}, _Result, State) ->
    {Out, Sent} = sent(State#{unmodelled := false}),
    {[{model, Model}], Out, Sent};
result(prompt, Result, State) ->
    Reason =
        case Result of
            #{~"stopReason" := Stop} when is_binary(Stop) -> Stop;
            _ -> ~""
        end,
    ended(Reason =:= ~"end_turn", Reason, tokens(Result), false, State).

%% The tokens a turn took, as the agent counts them in the prompt's answer:
%% its total where it gives one, otherwise what it read and wrote.
tokens(#{~"usage" := #{~"totalTokens" := Total}}) ->
    shikisha_proto:count(Total);
tokens(#{~"usage" := #{} = Usage}) ->
    shikisha_proto:count(
        shikisha_proto:count(maps:get(~"inputTokens", Usage, 0)) +
            shikisha_proto:count(maps:get(~"outputTokens", Usage, 0))
    );
tokens(_Result) ->
    0.

%% A conversation the agent no longer has, or cannot take up again after
%% all, goes on as a new one. For any other reason it is kept: the agent may
%% take it up the next time it is asked, once it is signed in again.
-spec failed(call(), term(), state()) -> step().
failed(prompt, Error, State) ->
    ended(false, reason(Error), 0, quota_error(Error), State);
failed({session, How}, #{~"code" := Code}, State) when
    How =/= new, (Code =:= ?NOT_FOUND orelse Code =:= ?NO_METHOD)
->
    {Out, Called} = new(State),
    {
        [{noise, ~"the agent did not take the conversation up again, this is a new one"}],
        Out,
        Called
    };
%% The prompts that waited do not run in a mode other than the one that was
%% asked for, whichever of the two asks more: the operator reads why and
%% sends them again. A turn that is at work goes on, and ends as it would.
failed({mode, _Mode}, Error, #{busy := false, queued := [_ | _]} = State) ->
    {[stopped(unchanged(Error), State)], [], State#{queued := []}};
failed({mode, _Mode}, Error, #{queued := [_ | _]} = State) ->
    Dropped = <<(unchanged(Error))/binary, ", the prompts that waited are dropped">>,
    {[{noise, Dropped}], [], State#{queued := []}};
failed({mode, _Mode}, Error, State) ->
    {[{noise, unchanged(Error)}], [], State};
%% A model the agent would not switch to leaves the prompts that waited
%% unsent, as a mode does: they would run on a model nobody picked.
failed({model, _Model}, Error, #{busy := false, queued := [_ | _]} = State) ->
    {[stopped(unmodelled(Error), State)], [], State#{queued := [], unmodelled := true}};
failed({model, _Model}, Error, State) ->
    {[{noise, unmodelled(Error)}], [], State#{queued := [], unmodelled := true}};
failed(_Opening, Error, State) ->
    {
        [stopped(reason(Error), State)],
        [],
        State#{session := undefined, queued := [], busy := false}
    }.

ended(Ok, Reason, Tokens, Quota, State) ->
    {Said, #{queued := Queued} = Quiet} = said(State#{busy := false, asked := #{}, tools := #{}}),
    Ended =
        {result,
            quota_result(Ok, Quota, #{
                ok => Ok,
                cost => spent(State),
                turns => 1,
                queued => length(Queued),
                reason => Reason,
                tokens => Tokens
            })},
    {Out, Sent} = sent(Quiet),
    {Said ++ [Ended], Out, Sent}.

both([], Out) -> Out;
both(First, Out) -> [First, Out].

unchanged(Error) ->
    <<"the agent did not change its mode: ", (reason(Error))/binary>>.

unmodelled(Error) ->
    <<"the agent did not change its model: ", (reason(Error))/binary>>.

%% The model the operator picked is asked for once the session is open, when
%% the agent is on another one. The session's config option names it.
picked(Result, #{session := Session, start := #{model := Model}} = State) when
    is_binary(Model), Model =/= ~""
->
    case model(Result) of
        Model ->
            {[], State};
        _ ->
            Params = #{sessionId => Session, configId => ~"model", value => Model},
            call({model, Model}, ~"session/set_config_option", Params, State)
    end;
picked(_Result, State) ->
    {[], State}.

%% What the session runs on until the agent takes the model picked: the one
%% it says it is on, else its name.
shown(Result, Name) ->
    case model(Result) of
        <<>> -> Name;
        Model -> Model
    end.

model(#{~"configOptions" := Options}) when is_list(Options) ->
    case
        [
            Value
         || #{~"id" := ~"model", ~"currentValue" := Value} <- Options,
            is_binary(Value),
            shikisha_proto:valid(Value),
            byte_size(Value) =< ?KEY_BYTES
        ]
    of
        [Value | _] -> Value;
        [] -> <<>>
    end;
model(_Result) ->
    <<>>.

%% The mode an operator picked is asked for when the session opens in
%% another one, as it does after the agent was started again.
wanted(Current, #{start := #{mode := Mode}} = State) when is_binary(Mode), Mode =/= Current ->
    mode(Mode, State);
wanted(_Current, State) ->
    {[], State}.

%% The end of prompts that never became a turn.
stopped(Reason, State) ->
    {result, #{ok => false, cost => spent(State), turns => 0, queued => 0, reason => Reason}}.

%% What the session cost since this agent started. An agent that keeps the
%% total of a conversation it took up again says so before the first prompt,
%% and that part was counted by the agent before it.
-spec spent(state()) -> number().
spent(#{cost := Cost, base := Base}) when Cost > Base ->
    Cost - Base;
spent(#{}) ->
    0.

%% A session to resume is resumed when the agent can, loaded when it can only
%% do that, and otherwise the agent starts a new one.
-spec entered(state()) -> step().
entered(#{start := #{session_id := Session}, able := Able} = State) when is_binary(Session) ->
    Params = (located(State))#{sessionId => Session},
    case Able of
        [resume | _] ->
            {Out, Called} = call({session, resume}, ~"session/resume", Params, State),
            {[], Out, Called};
        [load | _] ->
            {Out, Called} = call({session, load}, ~"session/load", Params, State),
            {[], Out, Called};
        _ ->
            {Out, Called} = new(State),
            {
                [{noise, ~"this agent cannot take a conversation up again, this is a new one"}],
                Out,
                Called
            }
    end;
entered(State) ->
    {Out, Called} = new(State),
    {[], Out, Called}.

%% The conversation there was is not asked for a second time.
new(#{start := Start} = State) ->
    call({session, new}, ~"session/new", located(State), State#{
        start := Start#{session_id := undefined}
    }).

located(#{start := #{cwd := Cwd} = Start}) ->
    #{cwd => Cwd, mcpServers => [served(Server) || Server <- maps:get(mcp, Start, [])]}.

served(#{name := Name, command := Command, args := Args, env := Env}) ->
    #{
        name => Name,
        command => Command,
        args => Args,
        env => [#{name => Key, value => Value} || {Key, Value} <- Env]
    }.

able(#{~"agentCapabilities" := #{} = Can}) ->
    Resume = [resume || #{~"sessionCapabilities" := #{~"resume" := #{}}} <- [Can]],
    Load = [load || #{~"loadSession" := true} <- [Can]],
    Resume ++ Load;
able(_Result) ->
    [].

named(#{~"agentInfo" := #{~"title" := Title}}) when is_binary(Title), Title =/= ~"" ->
    shikisha_proto:brief(Title);
named(#{~"agentInfo" := #{~"name" := Name}}) when is_binary(Name) ->
    shikisha_proto:brief(Name);
named(_Result) ->
    ~"".

current(#{~"modes" := #{~"currentModeId" := Mode}}) when is_binary(Mode) -> Mode;
current(_Result) -> ~"".

reason(#{~"message" := Message}) when is_binary(Message), Message =/= ~"" ->
    shikisha_proto:brief(Message);
reason(_Error) ->
    ~"error".

because(Message) ->
    #{~"message" => Message}.

%% Quota exhaustion is decoded from the error's structured fields first.
%% The message is fallen back on only when they are absent; fields present
%% but not recognised say nothing.
quota_error(#{~"code" := ?QUOTA_CODE, ~"data" := #{~"reason" := ?QUOTA_REASON}}) ->
    true;
quota_error(#{~"data" := _}) ->
    false;
quota_error(#{~"code" := ?QUOTA_CODE}) ->
    false;
quota_error(#{~"message" := Message}) when is_binary(Message) ->
    quota_text(Message);
quota_error(_Error) ->
    false.

%% Quota exhaustion rides only on a turn that failed.
quota_result(false, true, Result) ->
    Result#{quota => true};
quota_result(_Ok, _Quota, Result) ->
    Result.

%% Whether a failure's text says the operator's quota is exhausted, and not
%% something else that only looks like it.
quota_text(Text) when is_binary(Text) ->
    not matches(Text, ?QUOTA_VETO) andalso
        (matches(Text, ?QUOTA_SIGN) orelse
            (matches(Text, ?QUOTA_NOUN) andalso matches(Text, ?QUOTA_VERB))).

-spec matches(binary(), [binary()]) -> boolean().
matches(_Text, []) ->
    false;
matches(Text, [Pattern | Rest]) ->
    re:run(Text, Pattern, [caseless, {capture, none}]) =:= match orelse matches(Text, Rest).

-spec notified(binary(), map(), state()) -> step().
notified(~"session/update", #{~"update" := #{~"sessionUpdate" := Kind} = Update}, State) ->
    case State of
        #{session := undefined} -> told(Kind, Update, State);
        #{} -> update(Kind, Update, State)
    end;
notified(_Method, _Params, State) ->
    {[], [], State}.

%% Before the session is open. An agent that loads a session tells it again
%% from the start: the log has it already, or the operator never saw it. What
%% it says the session cost by then was spent before this agent started.
-spec told(term(), map(), state()) -> step().
told(~"usage_update", Update, State) ->
    case amount(Update) of
        undefined -> {[], [], State};
        Amount -> {[], [], State#{cost := Amount, base := Amount}}
    end;
told(_Kind, _Update, State) ->
    {[], [], State}.

%% A message has an id of its own where the agent gives one, and the next
%% message is not part of it.
-spec update(term(), map(), state()) -> step().
update(
    ~"agent_message_chunk",
    #{~"content" := #{~"type" := ~"text", ~"text" := Chunk}} = Update,
    State
) when
    is_binary(Chunk), Chunk =/= <<>>
->
    Message = maps:get(~"messageId", Update, undefined),
    {Said, #{text := Text, held := Held} = Same} =
        case State of
            #{message := Message} -> {[], State};
            #{} -> said(State)
        end,
    case Same#{text := [Text, Chunk], held := Held + byte_size(Chunk), message := Message} of
        #{held := Bytes} = Long when Bytes > ?TEXT_BYTES ->
            {More, Quiet} = said(Long),
            {Said ++ More, [], Quiet};
        Longer ->
            {Said, [], Longer}
    end;
%% A call is logged once, when the agent says what it runs: with the call
%% itself, or in an update when it first named the call alone. While it is
%% pending, that is a field its summary is made of: OpenCode names a call
%% with only its directory and sends the command after. One that starts or
%% ends unsaid is logged then, if anything is known of it. What a
%% call gave back is logged when it ends, in its first line, under the call.
%% Where something else was logged since the call was, that line names it.
update(Kind, #{~"toolCallId" := Tool} = Update, State) when
    is_binary(Tool), (Kind =:= ~"tool_call" orelse Kind =:= ~"tool_call_update")
->
    {Known, #{tools := Tools, last := Last, text := Text} = Kept} = known(Tool, Update, State),
    Status = status(Update),
    Tell =
        not is_map_key(told, Known) andalso
            (says(Status, input(Known)) orelse
                (Status =/= ~"pending" andalso map_size(maps:without([out, cut], Known)) > 0)),
    Call = [shikisha_proto:called(tool(Known), input(Known)) || Tell],
    Apart = not Tell andalso (not is_map_key(told, Known) orelse Last =/= Tool orelse Text =/= []),
    Outcome = outcome(Status, Tell orelse is_map_key(told, Known), Update, named(Apart, Known)),
    Left =
        case Status =:= ~"completed" orelse Status =:= ~"failed" of
            true -> maps:remove(Tool, Tools);
            false when Tell -> Tools#{Tool => Known#{told => true}};
            false -> Tools
        end,
    case Call ++ Outcome of
        [] ->
            {[], [], Kept#{tools := Left}};
        Lines ->
            {Said, Quiet} = said(Kept#{tools := Left}),
            {Said ++ [{log, Lines}], [], Quiet#{last := binary:copy(Tool)}}
    end;
update(~"current_mode_update", #{~"currentModeId" := Mode}, State) when is_binary(Mode) ->
    {[{mode, Mode}], [], State};
update(~"usage_update", Update, State) ->
    case amount(Update) of
        undefined -> {[], [], State};
        Amount -> {[], [], State#{cost := Amount}}
    end;
update(_Kind, _Update, State) ->
    {[], [], State}.

%% An amount of money that can be shown and added to, or none.
-spec amount(map()) -> number() | undefined.
amount(#{~"cost" := #{~"amount" := Amount, ~"currency" := ~"USD"}}) when is_number(Amount) ->
    case shikisha_proto:cost(Amount) of
        Amount -> Amount;
        _ -> undefined
    end;
amount(#{}) ->
    undefined.

status(#{~"status" := Status}) when is_binary(Status) -> Status;
status(#{}) -> ~"pending".

-spec said(state()) -> {[shikisha_proto:event()], state()}.
said(#{text := []} = State) ->
    {[], State};
said(#{text := Text} = State) ->
    Whole = iolist_to_binary(Text),
    {[{log, shikisha_proto:said(Whole)}], State#{text := [], held := 0}}.

%% A call is told in pieces: what it is first, and later updates that name
%% only what changed. A request for permission may name the call alone. What
%% an update leaves out, or gives as null, stays as it was.
known(Tool, Update, #{tools := Tools} = State) ->
    Changed =
        #{
            Key => Value
         || Key := Value <- maps:with([~"title", ~"kind", ~"rawInput"], Update), Value =/= null
        },
    Before = maps:get(Tool, Tools, #{}),
    Known =
        case Before of
            #{cut := true} ->
                maps:merge(Before, Changed);
            #{} ->
                case out(maps:get(out, Before, <<>>), whole(Update)) of
                    {Out, true} -> maps:merge(Before, Changed#{out => Out, cut => true});
                    {Out, false} -> maps:merge(Before, Changed#{out => Out})
                end
        end,
    Room =
        case map_size(Tools) >= ?TOOLS_MAX andalso not is_map_key(Tool, Tools) of
            true -> #{};
            false -> Tools
        end,
    {Known, State#{tools := Room#{Tool => Known}}}.

%% What a call gave back so far. ACP has an update replace what the one before
%% said; some agents send only what is new and leave the rest to the client.
%% Text that starts with what was had replaces it, other text is added, so
%% both read whole. Only the first ?OUT_MAX bytes are kept, and whether more
%% was cut off.
-spec out(binary(), binary()) -> {binary(), boolean()}.
out(Had, <<>>) ->
    {Had, false};
out(Had, New) ->
    Size = byte_size(Had),
    Whole =
        case New of
            <<Had:Size/binary, _/binary>> -> New;
            _ -> <<Had/binary, New/binary>>
        end,
    case byte_size(Whole) > ?OUT_MAX of
        true -> {shikisha_proto:cut(Whole, ?OUT_MAX), true};
        false -> {Whole, false}
    end.

%% Some agents end the title of a call with what it runs. The log says that
%% once: a title that ends with the summary of the call is cut there, and
%% one that is nothing else gives way to the kind of the call.
-spec tool(map()) -> binary().
tool(Known) ->
    Title = titled(Known),
    Summary = shikisha_proto:summary(input(Known)),
    Cut = byte_size(Title) - byte_size(Summary),
    case Title of
        <<Head:Cut/binary, Summary/binary>> when Summary =/= ~"" ->
            case string:trim(Head, trailing, ": ") of
                Short when is_binary(Short), Short =/= ~"" -> Short;
                _ -> titled(maps:remove(~"title", Known))
            end;
        _ ->
            Title
    end.

titled(#{~"title" := Title}) when is_binary(Title), Title =/= ~"" -> shikisha_proto:brief(Title);
titled(#{~"kind" := Kind}) when is_binary(Kind), Kind =/= ~"" -> shikisha_proto:brief(Kind);
titled(#{}) -> ~"tool".

input(#{~"rawInput" := #{} = Input}) -> Input;
input(#{}) -> #{}.

says(~"pending", Input) -> shikisha_proto:says(Input);
says(_Status, Input) -> map_size(Input) > 0.

%% What an update holds is read only when the call has ended: an agent sends
%% many of them for one call.
outcome(~"failed", _Told, Update, Known) ->
    Out = maps:get(out, Known, <<>>),
    [
        [{[red], <<"  ⎿ "/utf8, (name(Known))/binary, "error: ", (said(Update, Out))/binary>>}]
        | gave(Out, [red], Known)
    ];
outcome(~"completed", true, Update, Known) ->
    Out = maps:get(out, Known, <<>>),
    case said(Update, Out) of
        ~"" ->
            [];
        What ->
            [
                [{[dim], <<"  ⎿ "/utf8, (name(Known))/binary, What/binary>>}]
                | gave(Out, [dim], Known)
            ]
    end;
outcome(_Status, _Told, _Update, _Known) ->
    [].

%% The call an outcome is of, where it is not the line above.
named(true, Known) -> Known#{named => true};
named(false, Known) -> Known.

name(#{named := true} = Known) ->
    case input(Known) of
        Input when map_size(Input) =:= 0 -> <<(tool(Known))/binary, ": ">>;
        Input -> <<(tool(Known))/binary, " ", (shikisha_proto:summary(Input))/binary, ": ">>
    end;
name(#{}) ->
    ~"".

gave(Out, Style, Known) ->
    shikisha_proto:gave(Out, Style, maps:get(cut, Known, false)).

%% The line under the call: what its last update says when that is all it
%% gave back, or else the start of what it gave back. An agent that sends
%% only what is new would otherwise have its last piece stand for all of it.
said(Update, Out) ->
    case {whole(Update), printed(Update)} of
        {_, ~""} -> shikisha_proto:brief(Out);
        {Out, What} -> What;
        {_, _} -> shikisha_proto:brief(Out)
    end.

printed(Update) ->
    shikisha_proto:brief(iolist_to_binary(joined(~" ", items(Update)))).

%% Everything a call gave back, whole, one item under the other.
whole(Update) ->
    iolist_to_binary(joined(~"\n", items(Update))).

-spec joined(binary(), [binary()]) -> iodata().
joined(Between, [First | Rest]) -> [First | [[Between, Next] || Next <- Rest]];
joined(_Between, []) -> [].

-spec items(map()) -> [binary()].
items(#{~"content" := Content}) when is_list(Content) ->
    [Words || Item <- Content, Words <- [words(Item)], Words =/= ~""];
items(#{}) ->
    [].

-spec words(term()) -> binary().
words(#{~"type" := ~"content", ~"content" := #{~"type" := ~"text", ~"text" := Text}}) when
    is_binary(Text)
->
    Text;
words(#{~"type" := ~"diff", ~"path" := Path}) when is_binary(Path) ->
    Path;
words(_Item) ->
    ~"".

%% A request of the agent. The only one answered by an operator is the one
%% for permission; the rest is refused here, since nothing may wait forever.
%% Nothing is ever granted here.
%%
%% The agent picks the id of its request and may use it again once it has
%% the answer, for another call. So the name an operator answers by is made
%% here and never used twice: an answer cannot reach a request other than
%% the one that was read. The id itself goes back as it came.
-spec request(binary(), term(), map(), state()) -> step().
request(
    ~"session/request_permission",
    Id,
    #{~"toolCall" := #{~"toolCallId" := Tool} = Call, ~"options" := Options},
    #{asked := Asked} = State
) when is_binary(Tool), is_list(Options) ->
    {Known, Kept} = known(Tool, Call, State),
    {Said, Quiet} = said(Kept),
    Allow = option(~"allow_once", Options),
    Reject = option(~"reject_once", Options),
    Open = [Key || Key := {Same, _, _} <- Asked, Same =:= Id],
    case {State, answerable(Id)} of
        {#{busy := true}, true} when is_binary(Allow), Open =:= [], map_size(Asked) < ?ASKED_MAX ->
            Key = integer_to_binary(erlang:unique_integer([positive, monotonic])),
            Request = shikisha_proto:asked(Key, tool(Known), input(Known)),
            {Said ++ [Request], [], Quiet#{asked := Asked#{Key => {Id, Allow, Reject}}}};
        _ ->
            %% An answer to an id that is open twice is the answer to both.
            Closed = [{cancel, Key} || Key <- Open],
            Refused = {noise, ~"the agent asked for something no operator can allow once, refused"},
            {
                Said ++ Closed ++ [Refused],
                refused(Id, Reject),
                Quiet#{asked := maps:without(Open, Asked)}
            }
    end;
request(_Method, Id, _Params, State) ->
    Refusal = #{code => ?NO_METHOD, message => ~"Method not found"},
    {[], line(#{jsonrpc => ~"2.0", id => Id, error => Refusal}), State}.

answerable(Id) when is_integer(Id) -> true;
answerable(Id) when is_binary(Id) -> Id =/= ~"" andalso byte_size(Id) =< ?KEY_BYTES;
answerable(_Id) -> false.

option(Kind, Options) ->
    case [Id || #{~"kind" := Found, ~"optionId" := Id} <- Options, Found =:= Kind, is_binary(Id)] of
        [Id | _] -> Id;
        [] -> undefined
    end.

selected(Id, Option) ->
    outcome(Id, #{outcome => selected, optionId => Option}).

cancelled(Id) ->
    outcome(Id, #{outcome => cancelled}).

%% No, in the agent's own word for it where it has one. "Cancelled" is what
%% it is told of a turn that was stopped.
refused(Id, undefined) -> cancelled(Id);
refused(Id, Reject) -> selected(Id, Reject).

outcome(Id, Outcome) ->
    line(#{jsonrpc => ~"2.0", id => Id, result => #{outcome => Outcome}}).

line(Json) ->
    [json:encode(Json), $\n].
