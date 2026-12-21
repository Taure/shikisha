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
    modes/0, args/1, stderr/0, open/1, decode/2, user/2, allow/2, deny/3, interrupt/1, mode/2
]).
-export([code_change/1]).

-define(PROTOCOL, 1).
-define(ASKED_MAX, 64).
-define(KEY_BYTES, 256).
-define(TOOLS_MAX, 256).
-define(TEXT_BYTES, (256 bsl 10)).
-define(NOT_FOUND, -32002).
-define(NO_METHOD, -32601).

-type call() :: initialize | {session, new | resume | load} | prompt.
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
    text := iodata(),
    held := integer(),
    message := term(),
    cost := number(),
    base := number()
}.
-type step() :: {[shikisha_proto:event()], iodata(), state()}.

-export_type([state/0]).

%% The modes of an agent are its own, and one of them may answer every
%% request by itself. None can be picked from here.
-spec modes() -> [binary()].
modes() ->
    [].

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
        text => [],
        held => 0,
        message => undefined,
        cost => 0,
        base => 0
    }).

-spec decode(binary(), state()) -> step().
decode(Line, State) ->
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
    case State#{queued := Queued ++ [Text]} of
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

-spec closed(binary(), state()) -> state().
closed(Key, #{asked := Asked} = State) ->
    State#{asked := maps:remove(Key, Asked)}.

%% The turn is cancelled first, then every request it still waits on, which
%% the protocol leaves to the client. They are open no longer.
-spec interrupt(state()) -> step().
interrupt(#{session := Session, asked := Asked} = State) when is_binary(Session) ->
    Cancel = line(#{
        jsonrpc => ~"2.0", method => ~"session/cancel", params => #{sessionId => Session}
    }),
    Closed = [{cancel, Key} || <<Key/binary>> <- lists:sort(maps:keys(Asked))],
    Out = [Cancel | [cancelled(Id) || {Id, _, _} <- maps:values(Asked)]],
    {Closed, Out, State#{asked := #{}}};
%% No session yet: the prompts that wait for one are what there is to stop.
interrupt(#{queued := [_ | _]} = State) ->
    {[stopped(~"cancelled", State)], [], State#{queued := []}};
interrupt(State) ->
    {[], [], State}.

-spec mode(binary(), state()) -> {iodata(), state()}.
mode(_Mode, State) ->
    {[], State}.

-spec code_change(state()) -> state().
code_change(State) ->
    State.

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

sent(#{session := Session, busy := false, queued := [Text | Rest]} = State) when
    is_binary(Session)
->
    Params = #{sessionId => Session, prompt => [#{type => text, text => Text}]},
    call(prompt, ~"session/prompt", Params, State#{queued := Rest, busy := true});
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
            {Out, Sent} = sent(State#{session := Named}),
            {[{init, Named, Name, current(Result)}], Out, Sent};
        _ ->
            failed({session, new}, because(~"the agent named no session that can be kept"), State)
    end;
result(prompt, Result, State) ->
    Reason =
        case Result of
            #{~"stopReason" := Stop} when is_binary(Stop) -> Stop;
            _ -> ~""
        end,
    ended(Reason =:= ~"end_turn", Reason, State).

%% A conversation the agent no longer has, or cannot take up again after
%% all, goes on as a new one. For any other reason it is kept: the agent may
%% take it up the next time it is asked, once it is signed in again.
-spec failed(call(), term(), state()) -> step().
failed(prompt, Error, State) ->
    ended(false, reason(Error), State);
failed({session, How}, #{~"code" := Code}, State) when
    How =/= new, (Code =:= ?NOT_FOUND orelse Code =:= ?NO_METHOD)
->
    {Out, Called} = new(State),
    {
        [{noise, ~"the agent did not take the conversation up again, this is a new one"}],
        Out,
        Called
    };
failed(_Opening, Error, State) ->
    {
        [stopped(reason(Error), State)],
        [],
        State#{session := undefined, queued := [], busy := false}
    }.

ended(Ok, Reason, State) ->
    {Said, #{queued := Queued} = Quiet} = said(State#{busy := false, asked := #{}, tools := #{}}),
    Ended =
        {result, #{
            ok => Ok,
            cost => spent(State),
            turns => 1,
            queued => length(Queued),
            reason => Reason
        }},
    {Out, Sent} = sent(Quiet),
    {Said ++ [Ended], Out, Sent}.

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

located(#{start := #{cwd := Cwd}}) ->
    #{cwd => Cwd, mcpServers => []}.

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
%% itself, or in an update when it first named the call alone. One that
%% starts or ends unsaid is logged then, if anything is known of it.
update(Kind, #{~"toolCallId" := Tool} = Update, State) when
    is_binary(Tool), (Kind =:= ~"tool_call" orelse Kind =:= ~"tool_call_update")
->
    {Known, #{tools := Tools} = Kept} = known(Tool, Update, State),
    Status = status(Update),
    Tell =
        not is_map_key(told, Known) andalso
            (map_size(input(Known)) > 0 orelse
                (Status =/= ~"pending" andalso map_size(Known) > 0)),
    Call = [shikisha_proto:called(tool(Known), input(Known)) || Tell],
    Error = [
        [{[red], <<"  ⎿ error: "/utf8, (printed(Update))/binary>>}]
     || Status =:= ~"failed"
    ],
    Left =
        case Status =:= ~"completed" orelse Status =:= ~"failed" of
            true -> maps:remove(Tool, Tools);
            false when Tell -> Tools#{Tool => Known#{told => true}};
            false -> Tools
        end,
    case Call ++ Error of
        [] ->
            {[], [], Kept#{tools := Left}};
        Lines ->
            {Said, Quiet} = said(Kept#{tools := Left}),
            {Said ++ [{log, Lines}], [], Quiet}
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
    {[{log, shikisha_markdown:render(Whole)}], State#{text := [], held := 0}}.

%% A call is told in pieces: what it is first, and later updates that name
%% only what changed. A request for permission may name the call alone. What
%% an update leaves out, or gives as null, stays as it was.
known(Tool, Update, #{tools := Tools} = State) ->
    Changed =
        #{
            Key => Value
         || Key := Value <- maps:with([~"title", ~"kind", ~"rawInput"], Update), Value =/= null
        },
    Known = maps:merge(maps:get(Tool, Tools, #{}), Changed),
    Room =
        case map_size(Tools) >= ?TOOLS_MAX of
            true -> #{};
            false -> Tools
        end,
    {Known, State#{tools := Room#{Tool => Known}}}.

tool(#{~"title" := Title}) when is_binary(Title), Title =/= ~"" -> shikisha_proto:brief(Title);
tool(#{~"kind" := Kind}) when is_binary(Kind), Kind =/= ~"" -> shikisha_proto:brief(Kind);
tool(#{}) -> ~"tool".

input(#{~"rawInput" := #{} = Input}) -> Input;
input(#{}) -> #{}.

printed(#{~"content" := Content}) when is_list(Content) ->
    shikisha_proto:brief(iolist_to_binary([words(Item) || Item <- Content]));
printed(#{}) ->
    ~"".

-spec words(term()) -> binary().
words(#{~"type" := ~"content", ~"content" := #{~"type" := ~"text", ~"text" := Text}}) when
    is_binary(Text)
->
    Text;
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
