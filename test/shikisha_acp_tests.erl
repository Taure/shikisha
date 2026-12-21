-module(shikisha_acp_tests).

-include_lib("eunit/include/eunit.hrl").

static_test() ->
    ?assertEqual([], shikisha_acp:modes()),
    ?assertEqual(apart, shikisha_acp:stderr()),
    ?assertEqual(["--x"], shikisha_acp:args((start())#{args := ["--x"], model := ~"m"})),
    State = ready(),
    ?assertEqual({[], State}, shikisha_acp:mode(~"auto-approve", State)),
    ?assertEqual(State, shikisha_acp:code_change(State)).

%% Nothing is said to the agent before it answered `initialize`, and no
%% prompt goes before it has a session.
handshake_test() ->
    {Out, Opened} = shikisha_acp:open(start()),
    ?assertMatch(
        [
            #{
                ~"jsonrpc" := ~"2.0",
                ~"id" := 1,
                ~"method" := ~"initialize",
                ~"params" := #{~"protocolVersion" := 1, ~"clientCapabilities" := Can}
            }
        ] when map_size(Can) =:= 0,
        sent(Out)
    ),
    {[], Waiting} = shikisha_acp:user(~"first", Opened),
    {[], New, Initialized} = feed(reply(1, initialized(#{})), Waiting),
    ?assertMatch(
        [
            #{
                ~"id" := 2,
                ~"method" := ~"session/new",
                ~"params" := #{~"cwd" := ~"/work", ~"mcpServers" := []}
            }
        ],
        sent(New)
    ),
    {Events, Prompt, _Busy} = feed(
        reply(2, #{sessionId => ~"s1", modes => #{currentModeId => ~"ask"}}), Initialized
    ),
    ?assertEqual([{init, ~"s1", ~"fake", ~"ask"}], Events),
    ?assertMatch(
        [
            #{
                ~"id" := 3,
                ~"method" := ~"session/prompt",
                ~"params" := #{
                    ~"sessionId" := ~"s1", ~"prompt" := [#{~"type" := ~"text", ~"text" := ~"first"}]
                }
            }
        ],
        sent(Prompt)
    ).

%% The agent takes one prompt at a time. The next one goes when the turn
%% ended, and the result says that one waits.
queue_test() ->
    {One, Busy} = shikisha_acp:user(~"one", ready()),
    ?assertMatch([#{~"id" := 3, ~"method" := ~"session/prompt"}], sent(One)),
    {[], Queued} = shikisha_acp:user(~"two", Busy),
    {[{result, First}], Two, Second} = feed(reply(3, #{stopReason => ~"end_turn"}), Queued),
    ?assertEqual(#{ok => true, cost => 0, turns => 1, queued => 1, reason => ~"end_turn"}, First),
    ?assertMatch(
        [#{~"id" := 4, ~"params" := #{~"prompt" := [#{~"text" := ~"two"}]}}], sent(Two)
    ),
    {[{result, Last}], [], _Idle} = feed(reply(4, #{stopReason => ~"cancelled"}), Second),
    ?assertEqual(#{ok => false, cost => 0, turns => 1, queued => 0, reason => ~"cancelled"}, Last).

%% An answer comes in chunks and reaches the log as one message, before what
%% follows it.
chunks_test() ->
    {_, Busy} = shikisha_acp:user(~"go", ready()),
    {[], [], One} = feed(chunk(~"**he"), Busy),
    {[], [], Thought} = feed(
        update(#{sessionUpdate => agent_thought_chunk, content => text(~"hm")}), One
    ),
    {[], [], Two} = feed(chunk(~"llo**"), Thought),
    Call = #{
        sessionUpdate => tool_call,
        toolCallId => ~"t1",
        title => ~"bash",
        kind => execute,
        rawInput => #{command => ~"ls"}
    },
    {[{log, Said}, {log, [Called]}], [], Calling} = feed(update(Call), Two),
    ?assertEqual(shikisha_markdown:render(~"**hello**"), Said),
    ?assertEqual(shikisha_proto:called(~"bash", #{~"command" => ~"ls"}), Called),
    {[], [], More} = feed(chunk(~"done"), Calling),
    {[{log, Last}, {result, #{ok := true}}], [], _} = feed(
        reply(3, #{stopReason => ~"end_turn"}), More
    ),
    ?assertEqual(shikisha_markdown:render(~"done"), Last).

%% A message that never ends is not held for ever.
long_test() ->
    {_, Busy} = shikisha_acp:user(~"go", ready()),
    {[], [], Held} = feed(chunk(binary:copy(~"x", 200000)), Busy),
    ?assertMatch({[{log, [_ | _]}], [], _}, feed(chunk(binary:copy(~"y", 100000)), Held)).

updates_test() ->
    State = ready(),
    ?assertEqual(
        {[{mode, ~"plan"}], [], State},
        feed(update(#{sessionUpdate => current_mode_update, currentModeId => ~"plan"}), State)
    ),
    ?assertEqual(
        {[], [], State}, feed(update(#{sessionUpdate => available_commands_update}), State)
    ),
    ?assertEqual({[], [], State}, feed(#{jsonrpc => ~"2.0", method => ~"other/thing"}, State)),
    ?assertEqual({[], [], State}, feed(reply(99, #{}), State)),
    ?assertEqual({[{noise, ~"not json"}], [], State}, shikisha_acp:decode(~"not json", State)),
    ?assertEqual({[{noise, ~"[1]"}], [], State}, shikisha_acp:decode(~"[1]", State)),
    Failed = #{
        sessionUpdate => tool_call_update,
        toolCallId => ~"t1",
        status => failed,
        content => [#{type => content, content => text(~"exit 1\nmore")}]
    },
    ?assertMatch(
        {[{log, [[{[red], <<"  ⎿ error: exit 1…"/utf8>>}]]}], [], _}, feed(update(Failed), State)
    ).

%% What a turn cost is what the agent last said the session cost.
cost_test() ->
    {_, Busy} = shikisha_acp:user(~"go", ready()),
    Usage = fun(Cost) ->
        update(#{sessionUpdate => usage_update, used => 1, size => 2, cost => Cost})
    end,
    {[], [], Spent} = feed(Usage(#{amount => 0.25, currency => ~"USD"}), Busy),
    {[], [], Other} = feed(Usage(#{amount => 9, currency => ~"EUR"}), Spent),
    {[], [], Odd} = feed(Usage(#{amount => -1, currency => ~"USD"}), Other),
    ?assertMatch(
        {[{result, #{cost := 0.25}}], [], _}, feed(reply(3, #{stopReason => ~"end_turn"}), Odd)
    ).

%% A session to take up again is resumed where the agent can, loaded where
%% it can only do that, and what it then tells again is not logged twice.
resume_test() ->
    Resuming = (start())#{session_id := ~"old"},
    {[], Resume, Asked} = initialized(Resuming, #{
        sessionCapabilities => #{resume => #{}}, loadSession => true
    }),
    ?assertMatch(
        [
            #{
                ~"method" := ~"session/resume",
                ~"params" := #{~"sessionId" := ~"old", ~"cwd" := ~"/work", ~"mcpServers" := []}
            }
        ],
        sent(Resume)
    ),
    ?assertMatch({[{init, ~"old", ~"fake", ~""}], [], _}, feed(reply(2, #{}), Asked)),

    {[], Load, Loading} = initialized(Resuming, #{loadSession => true}),
    ?assertMatch(
        [#{~"method" := ~"session/load", ~"params" := #{~"sessionId" := ~"old"}}], sent(Load)
    ),
    {[], [], Replayed} = feed(chunk(~"told again"), Loading),
    {[{init, ~"old", ~"fake", ~""}], [], Loaded} = feed(reply(2, null), Replayed),
    {_, Busy} = shikisha_acp:user(~"go", Loaded),
    {[], [], Said} = feed(chunk(~"new"), Busy),
    {[{log, Lines}, {result, _}], [], _} = feed(reply(3, #{stopReason => ~"end_turn"}), Said),
    ?assertEqual(shikisha_markdown:render(~"new"), Lines).

%% An agent that cannot take a session up again, or fails to, starts a new
%% one, and the log says so.
renew_test() ->
    Resuming = (start())#{session_id := ~"old"},
    {[{noise, <<"this agent cannot", _/binary>>}], New, _} = initialized(Resuming, #{}),
    ?assertMatch([#{~"method" := ~"session/new"}], sent(New)),
    {[], _, Asked} = initialized(Resuming, #{sessionCapabilities => #{resume => #{}}}),
    {[{noise, <<"the agent did not", _/binary>>}], Again, Renewed} = feed(
        failure(2, ~"Resource not found"), Asked
    ),
    ?assertMatch([#{~"id" := 3, ~"method" := ~"session/new"}], sent(Again)),
    ?assertMatch(
        {[{init, ~"s2", ~"fake", ~""}], [], _}, feed(reply(3, #{sessionId => ~"s2"}), Renewed)
    ).

%% An agent that opens no session says why, the prompts that waited are
%% dropped, and the next one asks it again.
refused_test() ->
    {_, Opened} = shikisha_acp:open(start()),
    {[], Waiting} = shikisha_acp:user(~"first", Opened),
    {[], _, Initialized} = feed(reply(1, initialized(#{})), Waiting),
    {[{result, Result}], [], Shut} = feed(
        failure(2, ~"Authentication required\nrun the login"), Initialized
    ),
    ?assertEqual(
        #{ok => false, cost => 0, turns => 0, queued => 0, reason => ~"Authentication required…"},
        Result
    ),
    {Again, Retrying} = shikisha_acp:user(~"second", Shut),
    ?assertMatch([#{~"method" := ~"initialize"}], sent(Again)),
    {[], [], _} = feed(chunk(~"x"), Retrying),

    {[{result, #{ok := false, reason := Version}}], [], _} = feed(
        reply(1, #{protocolVersion => 2}), Opened
    ),
    ?assertEqual(~"the agent speaks another version of the protocol", Version),
    ?assertMatch(
        {[{result, #{ok := false, reason := ~"the agent named no session"}}], [], _},
        feed(reply(2, #{}), Initialized)
    ),
    ?assertMatch(
        {[{result, #{ok := false, reason := ~"error"}}], [], _},
        feed(#{jsonrpc => ~"2.0", id => 2, error => #{code => 1}}, Initialized)
    ).

%% A turn that fails ends, and the prompt that waited goes.
failed_turn_test() ->
    {_, Busy} = shikisha_acp:user(~"one", ready()),
    {[], Queued} = shikisha_acp:user(~"two", Busy),
    {[{result, Result}], Next, _} = feed(failure(3, ~"Internal error"), Queued),
    ?assertMatch(#{ok := false, queued := 1, reason := ~"Internal error"}, Result),
    ?assertMatch([#{~"method" := ~"session/prompt"}], sent(Next)).

%% A request names the call it is for and may say no more. What the call is
%% was told before.
permission_test() ->
    {_, Busy} = shikisha_acp:user(~"go", ready()),
    Call = #{
        sessionUpdate => tool_call,
        toolCallId => ~"t1",
        title => ~"bash",
        rawInput => #{command => ~"touch x"}
    },
    {_, [], Calling} = feed(update(Call), Busy),
    {[{permission, Request, _Detail}], [], Asked} = feed(
        ask(~"p-1", #{toolCallId => ~"t1"}, options()), Calling
    ),
    ?assertMatch(
        #{
            id := ~"p-1",
            tool := ~"bash",
            input := #{~"command" := ~"touch x"},
            summary := ~"touch x"
        },
        Request
    ),
    {Allowed, Answered} = shikisha_acp:allow(Request, Asked),
    ?assertEqual(
        [
            #{
                ~"jsonrpc" => ~"2.0",
                ~"id" => ~"p-1",
                ~"result" => #{~"outcome" => #{~"outcome" => ~"selected", ~"optionId" => ~"once"}}
            }
        ],
        sent(Allowed)
    ),
    ?assertEqual({[], Answered}, shikisha_acp:allow(Request, Answered)),
    ?assertEqual({[], Answered}, shikisha_acp:deny(Request, ~"no", Answered)),
    {Denied, _} = shikisha_acp:deny(Request, ~"not like this", Asked),
    ?assertMatch(
        [#{~"result" := #{~"outcome" := #{~"outcome" := ~"selected", ~"optionId" := ~"no"}}}],
        sent(Denied)
    ).

%% The id goes back as it came, a number as a number, and a request that
%% says nothing of its call is still one to answer.
bare_test() ->
    {[{permission, Request, _}], [], Asked} = feed(
        ask(7, #{toolCallId => ~"t7"}, options()), ready()
    ),
    ?assertMatch(
        #{id := ~"7", tool := ~"tool", input := Input} when map_size(Input) =:= 0, Request
    ),
    {Allowed, _} = shikisha_acp:allow(Request, Asked),
    ?assertMatch([#{~"id" := 7}], sent(Allowed)),
    Kind = ask(8, #{toolCallId => ~"t8", kind => ~"execute"}, [option(~"once", allow_once)]),
    {[{permission, Kinded, _}], [], Only} = feed(Kind, ready()),
    ?assertMatch(#{id := ~"8", tool := ~"execute"}, Kinded),
    {Denied, _} = shikisha_acp:deny(Kinded, ~"", Only),
    ?assertMatch(
        [#{~"id" := 8, ~"result" := #{~"outcome" := #{~"outcome" := ~"cancelled"}}}], sent(Denied)
    ).

%% What cannot be allowed for this once, or cannot be named by an operator,
%% is refused at once. Nothing is ever granted without an operator.
unanswerable_test_() ->
    Always = [option(~"always", allow_always), option(~"no", reject_once)],
    {[{permission, _, _}], [], Asked} = feed(ask(1, #{toolCallId => ~"t"}, options()), ready()),
    Full = lists:foldl(
        fun(Id, State) ->
            {[{permission, _, _}], [], Next} = feed(
                ask(Id, #{toolCallId => ~"t"}, options()), State
            ),
            Next
        end,
        ready(),
        lists:seq(1, 64)
    ),
    [
        fun() ->
            {Events, Out, _} = feed(ask(Id, #{toolCallId => ~"t"}, Options), State),
            ?assertMatch([{noise, <<"the agent asked for something", _/binary>>}], Events),
            ?assertMatch(
                [#{~"id" := _, ~"result" := #{~"outcome" := #{~"outcome" := ~"cancelled"}}}],
                sent(Out)
            )
        end
     || {Id, Options, State} <- [
            {2, Always, ready()},
            {2, [], ready()},
            {1, options(), Asked},
            {~"", options(), ready()},
            {null, options(), ready()},
            {1.5, options(), ready()},
            {binary:copy(~"x", 257), options(), ready()},
            {65, options(), Full}
        ]
    ].

%% Any other request of the agent gets an answer too, and it is no.
other_requests_test() ->
    Read = #{
        jsonrpc => ~"2.0",
        id => 50,
        method => ~"fs/read_text_file",
        params => #{path => ~"/etc/passwd"}
    },
    {[], Out, _} = feed(Read, ready()),
    ?assertMatch([#{~"id" := 50, ~"error" := #{~"code" := -32601}}], sent(Out)),
    Odd = #{jsonrpc => ~"2.0", id => 51, method => ~"session/request_permission", params => #{}},
    {[], Refused, _} = feed(Odd, ready()),
    ?assertMatch([#{~"id" := 51, ~"error" := #{~"code" := -32601}}], sent(Refused)).

%% The turn is cancelled first and then what it waits on, and the session is
%% told which requests are open no longer.
interrupt_test() ->
    {_, Busy} = shikisha_acp:user(~"go", ready()),
    {_, [], One} = feed(ask(7, #{toolCallId => ~"a"}, options()), Busy),
    {[{permission, Request, _}], [], Two} = feed(ask(~"p", #{toolCallId => ~"b"}, options()), One),
    {Events, Out, Cancelled} = shikisha_acp:interrupt(Two),
    ?assertEqual([{cancel, ~"7"}, {cancel, ~"p"}], Events),
    [First | Rest] = sent(Out),
    ?assertEqual(
        #{
            ~"jsonrpc" => ~"2.0",
            ~"method" => ~"session/cancel",
            ~"params" => #{~"sessionId" => ~"s1"}
        },
        First
    ),
    ?assertEqual(
        [7, ~"p"],
        lists:sort([
            Id
         || #{~"id" := Id, ~"result" := #{~"outcome" := #{~"outcome" := ~"cancelled"}}} <- Rest
        ])
    ),
    ?assertEqual({[], Cancelled}, shikisha_acp:allow(Request, Cancelled)),
    {_, Opened} = shikisha_acp:open(start()),
    ?assertEqual({[], [], Opened}, shikisha_acp:interrupt(Opened)).

%% Before the agent has a session, what an interrupt stops is the prompt that
%% waits for one. The session still opens, and takes the next prompt.
early_interrupt_test() ->
    {_, Opened} = shikisha_acp:open(start()),
    {[], Waiting} = shikisha_acp:user(~"first", Opened),
    {[{result, Result}], [], Stopped} = shikisha_acp:interrupt(Waiting),
    ?assertEqual(
        #{ok => false, cost => 0, turns => 0, queued => 0, reason => ~"cancelled"}, Result
    ),
    {[], _, Initialized} = feed(reply(1, initialized(#{})), Stopped),
    {[{init, ~"s1", ~"fake", ~""}], [], Ready} = feed(reply(2, #{sessionId => ~"s1"}), Initialized),
    {Prompt, _} = shikisha_acp:user(~"second", Ready),
    ?assertMatch([#{~"params" := #{~"prompt" := [#{~"text" := ~"second"}]}}], sent(Prompt)).

start() ->
    #{cwd => ~"/work", session_id => undefined, model => ~"", mode => undefined, args => []}.

%% A session that is open and waits for a prompt. The next call is number 3.
ready() ->
    {[], _, Initialized} = initialized(start(), #{}),
    {[{init, ~"s1", ~"fake", ~""}], [], Ready} = feed(reply(2, #{sessionId => ~"s1"}), Initialized),
    Ready.

initialized(Start, Can) ->
    {_, Opened} = shikisha_acp:open(Start),
    feed(reply(1, initialized(Can)), Opened).

initialized(Can) ->
    #{protocolVersion => 1, agentCapabilities => Can, agentInfo => #{name => ~"fake"}}.

feed(Json, State) ->
    shikisha_acp:decode(iolist_to_binary(json:encode(Json)), State).

sent(Out) ->
    [json:decode(Line) || Line <- binary:split(iolist_to_binary(Out), ~"\n", [global, trim_all])].

reply(Id, Result) ->
    #{jsonrpc => ~"2.0", id => Id, result => Result}.

failure(Id, Message) ->
    #{jsonrpc => ~"2.0", id => Id, error => #{code => -32000, message => Message}}.

update(Update) ->
    #{
        jsonrpc => ~"2.0",
        method => ~"session/update",
        params => #{sessionId => ~"s1", update => Update}
    }.

chunk(Text) ->
    update(#{sessionUpdate => agent_message_chunk, content => text(Text)}).

text(Text) ->
    #{type => text, text => Text}.

ask(Id, ToolCall, Options) ->
    #{
        jsonrpc => ~"2.0",
        id => Id,
        method => ~"session/request_permission",
        params => #{sessionId => ~"s1", toolCall => ToolCall, options => Options}
    }.

options() ->
    [option(~"always", allow_always), option(~"once", allow_once), option(~"no", reject_once)].

option(Id, Kind) ->
    #{optionId => Id, name => Id, kind => Kind}.
