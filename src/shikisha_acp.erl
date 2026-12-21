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

-type call() :: initialize | {session, new | resume | load} | prompt.
-type state() :: #{
    start := shikisha_driver:start(),
    next := integer(),
    calls := #{term() => call()},
    session := binary() | undefined,
    agent := binary(),
    queued := [binary()],
    busy := boolean(),
    asked := #{binary() => {term(), binary(), binary() | undefined}},
    tools := #{binary() => map()},
    text := iodata(),
    held := integer(),
    cost := number()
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
        session => undefined,
        agent => ~"",
        queued => [],
        busy => false,
        asked => #{},
        tools => #{},
        text => [],
        held => 0,
        cost => 0
    }).

-spec decode(binary(), state()) -> step().
decode(Line, State) ->
    try json:decode(Line) of
        #{} = Json -> message(Json, State);
        _ -> {[{noise, Line}], [], State}
    catch
        error:_ -> {[{noise, shikisha_proto:noise(Line)}], [], State}
    end.

%% An agent whose session never opened is asked again, so that the operator
%% reads why not each time they try.
-spec user(binary(), state()) -> {iodata(), state()}.
user(Text, #{queued := Queued} = State) ->
    case State#{queued := Queued ++ [Text]} of
        #{session := undefined, calls := Calls} = Waiting when map_size(Calls) =:= 0 ->
            initialize(Waiting);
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
        #{Key := {Id, _Allow, undefined}} -> {cancelled(Id), closed(Key, State)};
        #{Key := {Id, _Allow, Reject}} -> {selected(Id, Reject), closed(Key, State)};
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
interrupt(#{queued := [_ | _], cost := Cost} = State) ->
    Ended = {result, #{ok => false, cost => Cost, turns => 0, queued => 0, reason => ~"cancelled"}},
    {[Ended], [], State#{queued := []}};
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

%% The next prompt, when the agent has a session and no prompt at work.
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
        #{~"error" := Error} -> failed(Kind, reason(Error), Answered);
        #{} -> failed(Kind, ~"no result", Answered)
    end;
message(#{}, State) ->
    {[], [], State}.

-spec result(call(), term(), state()) -> step().
result(initialize, #{~"protocolVersion" := ?PROTOCOL} = Result, State) ->
    entered(able(Result), State#{agent := named(Result)});
result(initialize, _Result, State) ->
    failed(initialize, ~"the agent speaks another version of the protocol", State);
result({session, _How}, Result, #{session := Asked, agent := Agent} = State) ->
    Given =
        case Result of
            #{~"sessionId" := Id} when is_binary(Id) -> Id;
            _ -> Asked
        end,
    case Given of
        undefined ->
            failed({session, new}, ~"the agent named no session", State);
        Session ->
            {Out, Sent} = sent(State#{session := Session}),
            {[{init, Session, Agent, current(Result)}], Out, Sent}
    end;
result(prompt, Result, State) ->
    Reason =
        case Result of
            #{~"stopReason" := Stop} when is_binary(Stop) -> Stop;
            _ -> ~""
        end,
    ended(Reason =:= ~"end_turn", Reason, State).

-spec failed(call(), binary(), state()) -> step().
failed(prompt, Reason, State) ->
    ended(false, Reason, State);
failed({session, How}, _Reason, State) when How =/= new ->
    {Out, Called} = new(State#{session := undefined}),
    {
        [{noise, ~"the agent did not take the conversation up again, this is a new one"}],
        Out,
        Called
    };
failed(_Opening, Reason, State) ->
    Ended = {result, #{ok => false, cost => 0, turns => 0, queued => 0, reason => Reason}},
    {[Ended], [], State#{session := undefined, queued := [], busy := false}}.

%% The end of a turn: what the agent said last, the result, the next prompt.
ended(Ok, Reason, #{cost := Cost} = State) ->
    {Said, #{queued := Queued} = Quiet} = said(State#{busy := false, asked := #{}, tools := #{}}),
    Ended =
        {result, #{ok => Ok, cost => Cost, turns => 1, queued => length(Queued), reason => Reason}},
    {Out, Sent} = sent(Quiet),
    {Said ++ [Ended], Out, Sent}.

%% A session to resume is resumed when the agent can, loaded when it can only
%% do that, and otherwise the agent starts a new one.
entered(Able, #{start := #{session_id := Session}} = State) when is_binary(Session) ->
    Params = (located(State))#{sessionId => Session},
    case Able of
        [resume | _] ->
            {Out, Called} = call({session, resume}, ~"session/resume", Params, State),
            {[], Out, Called#{session := Session}};
        [load | _] ->
            {Out, Called} = call({session, load}, ~"session/load", Params, State),
            {[], Out, Called#{session := Session}};
        [] ->
            {Out, Called} = new(State),
            {
                [{noise, ~"this agent cannot take a conversation up again, this is a new one"}],
                Out,
                Called
            }
    end;
entered(_Able, State) ->
    {Out, Called} = new(State),
    {[], Out, Called}.

new(State) ->
    call({session, new}, ~"session/new", located(State), State).

located(#{start := #{cwd := Cwd}}) ->
    #{cwd => Cwd, mcpServers => []}.

able(#{~"agentCapabilities" := #{} = Can}) ->
    Resume = [resume || #{~"sessionCapabilities" := #{~"resume" := #{}}} <- [Can]],
    Load = [load || #{~"loadSession" := true} <- [Can]],
    Resume ++ Load;
able(_Result) ->
    [].

named(#{~"agentInfo" := #{~"name" := Name}}) when is_binary(Name) -> shikisha_proto:brief(Name);
named(_Result) -> ~"".

current(#{~"modes" := #{~"currentModeId" := Mode}}) when is_binary(Mode) -> Mode;
current(_Result) -> ~"".

reason(#{~"message" := Message}) when is_binary(Message), Message =/= ~"" ->
    shikisha_proto:brief(Message);
reason(_Error) ->
    ~"error".

-spec notified(binary(), map(), state()) -> step().
notified(~"session/update", #{~"update" := #{~"sessionUpdate" := Kind} = Update}, State) ->
    #{calls := Calls} = State,
    %% An agent that loads a session tells it again from the start. The log
    %% has it already, or the operator never saw it.
    case lists:member({session, load}, maps:values(Calls)) of
        true -> {[], [], State};
        false -> update(Kind, Update, State)
    end;
notified(_Method, _Params, State) ->
    {[], [], State}.

-spec update(term(), map(), state()) -> step().
update(~"agent_message_chunk", #{~"content" := #{~"type" := ~"text", ~"text" := Chunk}}, State) when
    is_binary(Chunk), Chunk =/= <<>>
->
    #{text := Text, held := Held} = State,
    case State#{text := [Text, Chunk], held := Held + byte_size(Chunk)} of
        #{held := Bytes} = Long when Bytes > ?TEXT_BYTES ->
            {Said, Quiet} = said(Long),
            {Said, [], Quiet};
        Longer ->
            {[], [], Longer}
    end;
update(~"tool_call", #{~"toolCallId" := Tool} = Update, State) when is_binary(Tool) ->
    {Known, Kept} = known(Tool, Update, State),
    {Said, Quiet} = said(Kept),
    {Said ++ [{log, [shikisha_proto:called(tool(Known), input(Known))]}], [], Quiet};
update(~"tool_call_update", #{~"toolCallId" := Tool} = Update, State) when is_binary(Tool) ->
    {_Known, #{tools := Tools} = Kept} = known(Tool, Update, State),
    case Update of
        #{~"status" := ~"failed"} ->
            Line = [{[red], <<"  ⎿ error: "/utf8, (printed(Update))/binary>>}],
            {Said, Quiet} = said(Kept#{tools := maps:remove(Tool, Tools)}),
            {Said ++ [{log, [Line]}], [], Quiet};
        #{~"status" := ~"completed"} ->
            {[], [], Kept#{tools := maps:remove(Tool, Tools)}};
        #{} ->
            {[], [], Kept}
    end;
update(~"current_mode_update", #{~"currentModeId" := Mode}, State) when is_binary(Mode) ->
    {[{mode, Mode}], [], State};
update(~"usage_update", #{~"cost" := #{~"amount" := Amount, ~"currency" := ~"USD"}}, State) when
    is_number(Amount), Amount >= 0
->
    {[], [], State#{cost := Amount}};
update(_Kind, _Update, State) ->
    {[], [], State}.

%% What the agent said since the last line of the log, as one message.
-spec said(state()) -> {[shikisha_proto:event()], state()}.
said(#{text := []} = State) ->
    {[], State};
said(#{text := Text} = State) ->
    Whole = iolist_to_binary(Text),
    {[{log, shikisha_markdown:render(Whole)}], State#{text := [], held := 0}}.

%% A call is told in pieces: what it is first, and later updates that name
%% only what changed. A request for permission may name the call alone.
known(Tool, Update, #{tools := Tools} = State) ->
    Known = maps:merge(
        maps:get(Tool, Tools, #{}), maps:with([~"title", ~"kind", ~"rawInput"], Update)
    ),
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
-spec request(binary(), term(), map(), state()) -> step().
request(
    ~"session/request_permission",
    Id,
    #{~"toolCall" := #{~"toolCallId" := Tool} = Call, ~"options" := Options},
    #{asked := Asked} = State
) when is_binary(Tool), is_list(Options) ->
    Key = key(Id),
    {Known, Kept} = known(Tool, Call, State),
    {Said, Quiet} = said(Kept),
    Named = Key =/= ~"" andalso byte_size(Key) =< ?KEY_BYTES andalso not is_map_key(Key, Asked),
    case option(~"allow_once", Options) of
        Allow when is_binary(Allow), Named, map_size(Asked) < ?ASKED_MAX ->
            Wait = {Id, Allow, option(~"reject_once", Options)},
            Request = shikisha_proto:asked(Key, tool(Known), input(Known)),
            {Said ++ [Request], [], Quiet#{asked := Asked#{Key => Wait}}};
        _ ->
            Refused =
                {noise, ~"the agent asked for something that cannot be allowed once, refused"},
            {Said ++ [Refused], cancelled(Id), Quiet}
    end;
request(_Method, Id, _Params, State) ->
    Refusal = #{code => -32601, message => ~"Method not found"},
    {[], line(#{jsonrpc => ~"2.0", id => Id, error => Refusal}), State}.

%% The name an operator answers by. The id itself goes back as it came.
key(Id) when is_integer(Id) -> integer_to_binary(Id);
key(Id) when is_binary(Id) -> Id;
key(_Id) -> ~"".

option(Kind, Options) ->
    case [Id || #{~"kind" := Found, ~"optionId" := Id} <- Options, Found =:= Kind, is_binary(Id)] of
        [Id | _] -> Id;
        [] -> undefined
    end.

selected(Id, Option) ->
    outcome(Id, #{outcome => selected, optionId => Option}).

cancelled(Id) ->
    outcome(Id, #{outcome => cancelled}).

outcome(Id, Outcome) ->
    line(#{jsonrpc => ~"2.0", id => Id, result => #{outcome => Outcome}}).

line(Json) ->
    [json:encode(Json), $\n].
