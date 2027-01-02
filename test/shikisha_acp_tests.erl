-module(shikisha_acp_tests).

-include_lib("eunit/include/eunit.hrl").

static_test() ->
    ?assertEqual([], shikisha_acp:modes(opencode)),
    ?assertEqual([~"accept-edits", ~"ask", ~"smart-approve"], shikisha_acp:modes(vibe)),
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
    ?assertEqual(
        #{ok => true, cost => 0, turns => 1, queued => 1, reason => ~"end_turn", tokens => 0}, First
    ),
    ?assertMatch(
        [#{~"id" := 4, ~"params" := #{~"prompt" := [#{~"text" := ~"two"}]}}], sent(Two)
    ),
    {[{result, Last}], [], _Idle} = feed(reply(4, #{stopReason => ~"cancelled"}), Second),
    ?assertEqual(
        #{ok => false, cost => 0, turns => 1, queued => 0, reason => ~"cancelled", tokens => 0},
        Last
    ).

%% The tokens of a turn are the agent's total where it gives one, otherwise
%% what it read and wrote.
tokens_test() ->
    Turn = fun(Usage) ->
        {_, Busy} = shikisha_acp:user(~"one", ready()),
        {[{result, #{tokens := Tokens}}], _, _} =
            feed(reply(3, #{stopReason => ~"end_turn", usage => Usage}), Busy),
        Tokens
    end,
    ?assertEqual(
        1500,
        Turn(#{
            inputTokens => 1000, outputTokens => 200, cachedReadTokens => 800, totalTokens => 1500
        })
    ),
    ?assertEqual(1200, Turn(#{inputTokens => 1000, outputTokens => 200})),
    ?assertEqual(200, Turn(#{inputTokens => -5, outputTokens => 200})),
    ?assertEqual(0, Turn(#{totalTokens => ~"many"})).

%% A mode that asks is asked of the agent, and the prompt that comes after
%% waits for the answer. A mode that answers requests by itself is never
%% sent, whoever asks for it.
mode_test() ->
    State = ready(),
    {Out, Asked} = shikisha_acp:mode(~"ask", State),
    ?assertMatch(
        [
            #{
                ~"id" := 3,
                ~"method" := ~"session/set_mode",
                ~"params" := #{~"sessionId" := ~"s1", ~"modeId" := ~"ask"}
            }
        ],
        sent(Out)
    ),
    {[], Waiting} = shikisha_acp:user(~"go", Asked),
    {[{mode, ~"ask"}], Prompt, _} = feed(reply(3, #{}), Waiting),
    ?assertMatch([#{~"id" := 4, ~"method" := ~"session/prompt"}], sent(Prompt)),
    %% Refused: the prompt that waited for the mode does not run without it.
    {[{result, Result}], [], Shut} = feed(failure(3, -32602, ~"Invalid params"), Waiting),
    ?assertMatch(
        #{ok := false, turns := 0, reason := ~"the agent did not change its mode: Invalid params"},
        Result
    ),
    {Next, _} = shikisha_acp:user(~"again", Shut),
    ?assertMatch([#{~"params" := #{~"prompt" := [#{~"text" := ~"again"}]}}], sent(Next)),
    ?assertMatch(
        {[{noise, <<"the agent did not change its mode", _/binary>>}], [], _},
        feed(failure(3, -32602, ~"Invalid params"), Asked)
    ),
    _ = [
        ?assertEqual({[], State}, shikisha_acp:mode(Mode, State))
     || Mode <- [~"auto-approve", ~"plan", ~"yolo", ~""]
    ].

%% An interrupt stops the prompt that waits for the mode. It does not run
%% when the answer comes after all.
mode_interrupt_test() ->
    {_, Asked} = shikisha_acp:mode(~"ask", ready()),
    {[], Waiting} = shikisha_acp:user(~"go", Asked),
    {[{result, Result}], [], Stopped} = shikisha_acp:interrupt(Waiting),
    ?assertMatch(#{ok := false, turns := 0, queued := 0, reason := ~"cancelled"}, Result),
    ?assertMatch({[{mode, ~"ask"}], [], _}, feed(reply(3, #{}), Stopped)).

%% A mode refused while a turn is at work: the turn goes on, and the prompt
%% that waited behind it does not run in the mode that was refused.
mode_refused_busy_test() ->
    {_, Asked} = shikisha_acp:mode(~"ask", busy()),
    {[], Queued} = shikisha_acp:user(~"next", Asked),
    {[{noise, Why}], [], Refused} = feed(failure(4, -32602, ~"Invalid params"), Queued),
    ?assertEqual(
        ~"the agent did not change its mode: Invalid params, the prompts that waited are dropped",
        Why
    ),
    ?assertMatch(
        {[{result, #{ok := true, queued := 0}}], [], _},
        feed(reply(3, #{stopReason => ~"end_turn"}), Refused)
    ).

%% The mode an operator picked is asked for when the session opens in
%% another one, before the first prompt, and not when it opens in that one.
mode_at_start_test() ->
    Picked = (start())#{mode := ~"ask"},
    {_, Opened} = shikisha_acp:open(Picked),
    {[], Waiting} = shikisha_acp:user(~"go", Opened),
    {[], _, Initialized} = feed(reply(1, initialized(#{})), Waiting),
    Opens = fun(Mode) ->
        feed(reply(2, #{sessionId => ~"s1", modes => #{currentModeId => Mode}}), Initialized)
    end,
    {[{init, ~"s1", ~"fake", ~"accept-edits"}], Out, Asked} = Opens(~"accept-edits"),
    ?assertMatch(
        [#{~"id" := 3, ~"method" := ~"session/set_mode", ~"params" := #{~"modeId" := ~"ask"}}],
        sent(Out)
    ),
    {[{mode, ~"ask"}], Prompt, _} = feed(reply(3, #{}), Asked),
    ?assertMatch([#{~"method" := ~"session/prompt"}], sent(Prompt)),
    {[{init, ~"s1", ~"fake", ~"ask"}], Same, _} = Opens(~"ask"),
    ?assertMatch([#{~"method" := ~"session/prompt"}], sent(Same)),
    %% One that is picked before there is a session is kept for it.
    {_, Plain} = shikisha_acp:open(start()),
    {[], Later} = shikisha_acp:mode(~"ask", Plain),
    {[], _, Ready} = feed(reply(1, initialized(#{})), Later),
    {[{init, _, _, ~""}], Set, _} = feed(reply(2, #{sessionId => ~"s1"}), Ready),
    ?assertMatch([#{~"method" := ~"session/set_mode"}], sent(Set)).

%% The model picked is asked for once the session is open, and a prompt
%% waits for it. The session shows the model the agent is on until it takes
%% the one picked. One the agent is already on is not asked for again.
model_test() ->
    Picked = (start())#{model := ~"small"},
    {_, Opened} = shikisha_acp:open(Picked),
    {[], Waiting} = shikisha_acp:user(~"go", Opened),
    {[], _, Initialized} = feed(reply(1, initialized(#{})), Waiting),
    Opens = fun(Model) ->
        feed(reply(2, #{sessionId => ~"s1", configOptions => options(Model)}), Initialized)
    end,
    {[{init, ~"s1", ~"large", ~""}], Out, Asked} = Opens(~"large"),
    ?assertMatch(
        [
            #{
                ~"id" := 3,
                ~"method" := ~"session/set_config_option",
                ~"params" := #{~"sessionId" := ~"s1", ~"configId" := ~"model", ~"value" := ~"small"}
            }
        ],
        sent(Out)
    ),
    {[{model, ~"small"}], Prompt, _} = feed(reply(3, #{configOptions => options(~"small")}), Asked),
    ?assertMatch([#{~"method" := ~"session/prompt"}], sent(Prompt)),
    {[{init, ~"s1", ~"small", ~""}], Same, _} = Opens(~"small"),
    ?assertMatch([#{~"method" := ~"session/prompt"}], sent(Same)).

%% Without a model picked, the session shows the one the agent is on, and
%% the agent's name when it says none.
model_shown_test() ->
    {[], _, Initialized} = initialized(start(), #{}),
    Opens = fun(Result) -> feed(reply(2, Result#{sessionId => ~"s1"}), Initialized) end,
    {[{init, ~"s1", ~"large", ~""}], [], _} = Opens(#{configOptions => options(~"large")}),
    {[{init, ~"s1", ~"fake", ~""}], [], _} = Opens(#{configOptions => options(42)}),
    {[{init, ~"s1", ~"fake", ~""}], [], _} = Opens(#{configOptions => [#{id => ~"mode"}]}),
    {[{init, ~"s1", ~"fake", ~""}], [], _} = Opens(#{configOptions => ~"large"}),
    Long = binary:copy(~"m", 300),
    {[{init, ~"s1", ~"fake", ~""}], [], _} = Opens(#{configOptions => options(Long)}).

%% A model the agent will not switch to leaves the prompts that waited
%% unsent: they would run on a model nobody picked. The next prompt asks
%% for it again first, and runs only once the agent takes it.
model_refused_test() ->
    {_, Opened} = shikisha_acp:open((start())#{model := ~"small"}),
    {[], Waiting} = shikisha_acp:user(~"go", Opened),
    {[], _, Initialized} = feed(reply(1, initialized(#{})), Waiting),
    {[{init, _, _, _}], _, Asked} = feed(
        reply(2, #{sessionId => ~"s1", configOptions => options(~"large")}), Initialized
    ),
    {[{result, #{ok := false, reason := Reason}}], [], Dropped} = feed(
        failure(3, ~"Unknown model"), Asked
    ),
    ?assertEqual(~"the agent did not change its model: Unknown model", Reason),
    {Later, Again} = shikisha_acp:user(~"next", Dropped),
    ?assertMatch(
        [
            #{
                ~"id" := 4,
                ~"method" := ~"session/set_config_option",
                ~"params" := #{~"value" := ~"small"}
            }
        ],
        sent(Later)
    ),
    {[{result, #{ok := false}}], [], Still} = feed(failure(4, ~"Unknown model"), Again),
    {Third, Asking} = shikisha_acp:user(~"third", Still),
    ?assertMatch([#{~"id" := 5, ~"method" := ~"session/set_config_option"}], sent(Third)),
    {[{model, ~"small"}], Prompt, Taken} = feed(
        reply(5, #{configOptions => options(~"small")}), Asking
    ),
    ?assertMatch([#{~"params" := #{~"prompt" := [#{~"text" := ~"third"}]}}], sent(Prompt)),
    {[{result, #{ok := true}}], [], Done} = feed(reply(6, #{stopReason => ~"end_turn"}), Taken),
    {Fourth, _} = shikisha_acp:user(~"fourth", Done),
    ?assertMatch([#{~"params" := #{~"prompt" := [#{~"text" := ~"fourth"}]}}], sent(Fourth)).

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
    ?assertEqual(shikisha_proto:said(~"**hello**"), Said),
    ?assertEqual(shikisha_proto:called(~"bash", #{~"command" => ~"ls"}), Called),
    {[], [], More} = feed(chunk(~"done"), Calling),
    {[{log, Last}, {result, #{ok := true}}], [], _} = feed(
        reply(3, #{stopReason => ~"end_turn"}), More
    ),
    ?assertEqual(shikisha_proto:said(~"done"), Last).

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
    %% The error in its first line, and all of it as detail.
    ?assertMatch(
        {
            [
                {log, [
                    [{[red], <<"  ⎿ tool: error: exit 1…"/utf8>>}],
                    {detail, [{[red], ~"    exit 1"}]},
                    {detail, [{[red], ~"    more"}]}
                ]}
            ],
            [],
            _
        },
        feed(update(Failed), State)
    ),
    %% A call that fails before it was logged is named with its error.
    {[{log, [Named, [{[red], _}] | _]}], [], _} = feed(update(Failed#{title => ~"bash"}), State),
    ?assertEqual(shikisha_proto:called(~"bash", #{}), Named),
    %% Of one that ends and was never told of, there is nothing to say, not
    %% even what it gave back.
    Ended = #{sessionUpdate => tool_call_update, toolCallId => ~"t9", status => completed},
    ?assertEqual({[], [], State}, feed(update(Ended), State)),
    Gave = Ended#{content => [#{type => content, content => text(~"out")}]},
    ?assertEqual({[], [], State}, feed(update(Gave), State)).

%% What a call gave back is read whole, from an agent that sends all of it in
%% each update, as ACP says, and from one that sends only what is new.
streamed_test() ->
    Call = #{
        sessionUpdate => tool_call,
        toolCallId => ~"t1",
        title => ~"bash",
        rawInput => #{command => ~"ls"}
    },
    {[{log, [_]}], [], Told} = feed(update(Call), busy()),
    Out = fun(Text) ->
        #{
            sessionUpdate => tool_call_update,
            toolCallId => ~"t1",
            status => in_progress,
            content => [#{type => content, content => text(Text)}]
        }
    end,
    Done = #{sessionUpdate => tool_call_update, toolCallId => ~"t1", status => completed},
    Whole = [
        [{[dim], <<"  ⎿ a…"/utf8>>}],
        {detail, [{[dim], ~"    a"}]},
        {detail, [{[dim], ~"    b"}]},
        {detail, [{[dim], ~"    c"}]}
    ],
    Fed = fun(Updates) -> fed(Updates, {[], [], Told}) end,
    ?assertMatch({[{log, Whole}], [], _}, Fed([Out(~"a\n"), Out(~"b\n"), Out(~"c\n"), Done])),
    %% The last piece, sent with the end, does not stand for the whole.
    Last = Done#{content => [#{type => content, content => text(~"c")}]},
    ?assertMatch({[{log, Whole}], [], _}, Fed([Out(~"a\n"), Out(~"b\n"), Last])),
    ?assertMatch(
        {[{log, Whole}], [], _}, Fed([Out(~"a\n"), Out(~"a\nb\n"), Out(~"a\nb\nc"), Done])
    ),
    %% The first megabyte is kept, and the log says the rest was not.
    Big = binary:copy(~"x", 1 bsl 20),
    {[{log, [Line | Rest]}], [], _} = Fed([Out(~"a\n"), Out(Big), Done]),
    ?assertEqual([{[dim], <<"  ⎿ a…"/utf8>>}], Line),
    ?assertEqual({detail, [{[dim], ~"    a"}]}, hd(Rest)),
    ?assertEqual(
        {detail, [{[dim], <<"    … the rest past 1 MB was not kept"/utf8>>}]}, lists:last(Rest)
    ),
    %% A replacement past a megabyte is cut too, not dropped.
    {[{log, [_ | Again]}], [], _} = Fed([Out(Big), Out(<<Big/binary, "y">>), Done]),
    ?assertEqual(
        {detail, [{[dim], <<"    … the rest past 1 MB was not kept"/utf8>>}]}, lists:last(Again)
    ).

%% An outcome under its own call is not named. One that comes after another
%% call or after text says which call it is of.
overlap_test() ->
    Call = fun(Id, Command) ->
        #{
            sessionUpdate => tool_call,
            toolCallId => Id,
            title => ~"bash",
            rawInput => #{command => Command}
        }
    end,
    Done = fun(Id, Out) ->
        #{
            sessionUpdate => tool_call_update,
            toolCallId => Id,
            status => completed,
            content => [#{type => content, content => text(Out)}]
        }
    end,
    Failed = #{sessionUpdate => tool_call_update, toolCallId => ~"a", status => failed},
    {_, [], One} = fed([Call(~"a", ~"ls")], {[], [], busy()}),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ x"/utf8>>}]]}], [], _}, feed(update(Done(~"a", ~"x")), One)
    ),
    {_, [], Two} = fed([Call(~"b", ~"pwd")], {[], [], One}),
    {[{log, [[{[dim], <<"  ⎿ bash ls: x"/utf8>>}]]}], [], After} =
        feed(update(Done(~"a", ~"x")), Two),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash pwd: y"/utf8>>}]]}], [], _},
        feed(update(Done(~"b", ~"y")), After)
    ),
    ?assertMatch(
        {[{log, [[{[red], <<"  ⎿ bash ls: error: "/utf8>>}]]}], [], _}, feed(update(Failed), Two)
    ),
    {[], [], Talking} = feed(chunk(~"hm"), One),
    ?assertMatch(
        {[{log, _}, {log, [[{[dim], <<"  ⎿ bash ls: x"/utf8>>}]]}], [], _},
        feed(update(Done(~"a", ~"x")), Talking)
    ),
    %% A call that fails before it was logged is named even with nothing
    %% known of it.
    ?assertMatch(
        {[{log, [[{[red], <<"  ⎿ tool: error: "/utf8>>}]]}], [], _},
        feed(update(Failed#{toolCallId => ~"c"}), One)
    ),
    %% A request, its answer or a mode logged between stand between too.
    Asked = fun(Ask, From) ->
        {[{permission, Permission, _}], [], Waiting} = feed(Ask, From),
        {Permission, Waiting}
    end,
    Other = ask(
        ~"p-1",
        #{toolCallId => ~"b", title => ~"bash", rawInput => #{command => ~"rm x"}},
        options()
    ),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash ls: x"/utf8>>}]]}], [], _},
        feed(update(Done(~"a", ~"x")), element(2, Asked(Other, One)))
    ),
    {Mine, Own} = Asked(ask(~"p-2", #{toolCallId => ~"a"}, options()), One),
    {_, Answered} = shikisha_acp:allow(Mine, Own),
    {[{log, [[{[dim], <<"  ⎿ bash ls: x"/utf8>>}]]}], [], _} = feed(
        update(Done(~"a", ~"x")), Answered
    ),
    {[{mode, _}], [], Moded} = feed(
        update(#{sessionUpdate => current_mode_update, currentModeId => ~"plan"}), One
    ),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash ls: x"/utf8>>}]]}], [], _},
        feed(update(Done(~"a", ~"x")), Moded)
    ),
    %% Text flushed by a request still stands between.
    {[], [], Talking2} = feed(chunk(~"hm"), One),
    {[{log, _}, {permission, _, _}], [], Flushed} = feed(
        ask(~"p-3", #{toolCallId => ~"a"}, options()), Talking2
    ),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash ls: x"/utf8>>}]]}], [], _},
        feed(update(Done(~"a", ~"x")), Flushed)
    ),
    %% So does an answer logged after another call, a refused request, and
    %% text that was let out for its length.
    {Later, ForA} = Asked(ask(~"p-4", #{toolCallId => ~"a"}, options()), Two),
    {_, [], Both} = fed([Call(~"c", ~"cat")], {[], [], ForA}),
    {_, Allowed} = shikisha_acp:allow(Later, Both),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash cat: y"/utf8>>}]]}], [], _},
        feed(update(Done(~"c", ~"y")), Allowed)
    ),
    {[{noise, _}], _, Refused} = feed(ask(~"p-5", #{toolCallId => ~"b"}, []), Two),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash pwd: y"/utf8>>}]]}], [], _},
        feed(update(Done(~"b", ~"y")), Refused)
    ),
    {[{log, _}], [], Long} = feed(chunk(binary:copy(~"x", 300 * 1024)), One),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash ls: x"/utf8>>}]]}], [], _},
        feed(update(Done(~"a", ~"x")), Long)
    ),
    %% And so do a prompt sent while the call runs, a line that is no JSON,
    %% and the reply that sets a mode.
    {_, Prompted} = shikisha_acp:user(~"next", One),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash ls: x"/utf8>>}]]}], [], _},
        feed(update(Done(~"a", ~"x")), Prompted)
    ),
    {[{noise, _}], [], Noisy} = shikisha_acp:decode(~"not json", One),
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash ls: x"/utf8>>}]]}], [], _},
        feed(update(Done(~"a", ~"x")), Noisy)
    ),
    %% A state from before calls were named had none logged last.
    ?assertEqual(One, shikisha_acp:code_change(One)),
    ?assertMatch(#{last := none}, shikisha_acp:code_change(maps:remove(last, One))),
    ?assertMatch(
        #{unmodelled := false, last := none},
        shikisha_acp:code_change(maps:without([last, unmodelled], One))
    ).

%% A full table of calls makes room only for a new one: an update to a call
%% already known keeps what was known of it.
full_tools_test() ->
    Call = fun(Id) ->
        #{
            sessionUpdate => tool_call,
            toolCallId => Id,
            title => ~"bash",
            rawInput => #{command => ~"ls"}
        }
    end,
    Ids = [integer_to_binary(N) || N <- lists:seq(1, 256)],
    {_, [], Full} = fed([Call(Id) || Id <- Ids], {[], [], busy()}),
    Going = #{sessionUpdate => tool_call_update, toolCallId => ~"1", status => in_progress},
    {[], [], Still} = feed(update(Going), Full),
    Done = #{
        sessionUpdate => tool_call_update,
        toolCallId => ~"2",
        status => completed,
        content => [#{type => content, content => text(~"ok")}]
    },
    %% Calls were logged after it, so its outcome names it.
    ?assertMatch(
        {[{log, [[{[dim], <<"  ⎿ bash ls: ok"/utf8>>}]]}], [], _}, feed(update(Done), Still)
    ).

%% A pending call named with only where it runs waits for what it runs.
named_late_test() ->
    Call = #{
        sessionUpdate => tool_call,
        toolCallId => ~"t1",
        title => ~"bash",
        kind => execute,
        status => pending,
        rawInput => #{cwd => ~"/work"}
    },
    {[], [], Named} = feed(update(Call), busy()),
    Running = Call#{
        sessionUpdate => tool_call_update,
        title => ~"echo hi",
        status => in_progress,
        rawInput => #{command => ~"echo hi", cwd => ~"/work"}
    },
    {[{log, [Line]}], [], _} = feed(update(Running), Named),
    ?assertMatch([_, _, {[dim], <<" echo hi", _/binary>>} | _], Line).

%% What a call runs may come after the call was named. It is logged once,
%% when that is known, and a null leaves what was said as it was.
late_input_test() ->
    Call = #{sessionUpdate => tool_call, toolCallId => ~"t1", title => ~"bash", rawInput => #{}},
    {[], [], Named} = feed(update(Call), busy()),
    Patch = #{
        sessionUpdate => tool_call_update,
        toolCallId => ~"t1",
        title => null,
        status => in_progress,
        rawInput => #{command => ~"make"}
    },
    {[{log, [Line]}], [], Told} = feed(update(Patch), Named),
    ?assertEqual(shikisha_proto:called(~"bash", #{~"command" => ~"make"}), Line),
    Nulls = Patch#{rawInput := null, kind => null},
    {[], [], Same} = feed(update(Nulls), Told),
    {[{permission, Request, _}], [], _} = feed(ask(9, #{toolCallId => ~"t1"}, options()), Same),
    ?assertMatch(#{tool := ~"bash", summary := ~"make"}, Request),
    {[], [], Done} = feed(update(Patch#{status := completed}), Same),
    ?assertEqual({[], [], Done}, feed(update(#{sessionUpdate => tool_call_update}), Done)),
    %% What it gave back is logged in its first line, a changed file by its path.
    Gave = fun(Content) ->
        {[{log, [Back | _]}], [], _} = feed(
            update(Patch#{status := completed, content => Content}), Same
        ),
        Back
    end,
    {[{log, [_ | Whole]}], [], _} = feed(
        update(Patch#{
            status := completed, content => [#{type => content, content => text(~"built\nin 2 s")}]
        }),
        Same
    ),
    ?assertEqual([{detail, [{[dim], ~"    built"}]}, {detail, [{[dim], ~"    in 2 s"}]}], Whole),
    ?assertEqual(
        [{[dim], <<"  ⎿ built…"/utf8>>}],
        Gave([#{type => content, content => text(~"built\nin 2 s")}])
    ),
    ?assertEqual(
        [{[dim], <<"  ⎿ /work/a.erl Created a.erl"/utf8>>}],
        Gave([
            #{type => diff, path => ~"/work/a.erl", oldText => null, newText => ~"x"},
            #{type => terminal, terminalId => ~"t"},
            #{type => content, content => text(~"Created a.erl")}
        ])
    ),
    %% A file is named by its path, whichever way the agent spells the field.
    Write = #{
        sessionUpdate => tool_call,
        toolCallId => ~"t4",
        title => ~"Writing a.erl",
        rawInput => #{filePath => ~"/work/a.erl", content => ~"x"}
    },
    {[{log, [Written]}], [], _} = feed(update(Write), busy()),
    ?assertEqual(
        [{[tan], ~"▸ "}, {[bold, tan], ~"Writing a.erl"}, {[dim], ~" /work/a.erl"}], Written
    ),
    %% One that says nothing of what it runs is logged when it starts.
    Bare = #{sessionUpdate => tool_call, toolCallId => ~"t2", kind => ~"read"},
    {[], [], Waiting} = feed(update(Bare), busy()),
    Started = #{sessionUpdate => tool_call_update, toolCallId => ~"t2", status => in_progress},
    {[{log, [Read]}], [], Running} = feed(update(Started), Waiting),
    ?assertEqual(shikisha_proto:called(~"read", #{}), Read),
    ?assertMatch({[], [], _}, feed(update(Started), Running)).

%% Some agents put what a call runs into its title as well. It is said once,
%% in the log and in the request.
title_test() ->
    Call = #{
        sessionUpdate => tool_call,
        toolCallId => ~"t1",
        title => ~"bash: echo hi > hello.txt",
        kind => ~"execute",
        rawInput => #{command => ~"echo hi > hello.txt"}
    },
    {[{log, [Line]}], [], Called} = feed(update(Call), busy()),
    ?assertEqual(shikisha_proto:called(~"bash", #{~"command" => ~"echo hi > hello.txt"}), Line),
    {[{permission, Request, _}], [], _} = feed(ask(9, #{toolCallId => ~"t1"}, options()), Called),
    ?assertMatch(#{tool := ~"bash", summary := ~"echo hi > hello.txt"}, Request),
    Named = fun(Title, Input) ->
        {[{log, [[_, {[bold, tan], Tool}, _]]}], [], _} = feed(
            update(Call#{title := Title, rawInput := Input}), busy()
        ),
        Tool
    end,
    Echo = #{command => ~"echo hi"},
    ?assertEqual(~"Run a command", Named(~"Run a command", Echo)),
    %% Only where the title ends with it: the same letters earlier in the
    %% title are part of the name.
    ?assertEqual(~"grep", Named(~"grep: re", #{pattern => ~"re"})),
    ?assertEqual(~"bash", Named(~"bash: sh", #{command => ~"sh"})),
    ?assertEqual(~"bash -c 'echo hi'", Named(~"bash -c 'echo hi'", Echo)),
    ?assertEqual(
        ~"Read a.erl (lines 1-20)", Named(~"Read a.erl (lines 1-20)", #{filePath => ~"a.erl"})
    ),
    %% A title that is only what the call runs gives way to the kind.
    ?assertEqual(~"execute", Named(~"echo hi", Echo#{})),
    ?assertEqual(~"hi", Named(~"hi", #{command => ~"echo hi"})).

%% A message with an id of its own is not part of the one before it.
messages_test() ->
    Part = fun(Id, Text) ->
        update(#{sessionUpdate => agent_message_chunk, messageId => Id, content => text(Text)})
    end,
    {[], [], One} = feed(Part(~"m1", ~"# Ti"), busy()),
    {[], [], Whole} = feed(Part(~"m1", ~"tle"), One),
    {[{log, First}], [], Next} = feed(Part(~"m2", ~"second"), Whole),
    ?assertEqual(shikisha_proto:said(~"# Title"), First),
    {[{log, Second}, {result, _}], [], _} = feed(reply(3, #{stopReason => ~"end_turn"}), Next),
    ?assertEqual(shikisha_proto:said(~"second"), Second).

%% What a turn cost is what the agent last said the session cost.
cost_test() ->
    {_, Busy} = shikisha_acp:user(~"go", ready()),
    Usage = fun(Cost) ->
        update(#{sessionUpdate => usage_update, used => 1, size => 2, cost => Cost})
    end,
    {[], [], Spent} = feed(Usage(#{amount => 0.25, currency => ~"USD"}), Busy),
    {[], [], Other} = feed(Usage(#{amount => 9, currency => ~"EUR"}), Spent),
    {[], [], Odd} = feed(Usage(#{amount => -1, currency => ~"USD"}), Other),
    {[], [], Huge} = feed(Usage(#{amount => 1.0e9, currency => ~"USD"}), Odd),
    {[], [], Wide} = feed(Usage(#{amount => 1 bsl 2000, currency => ~"USD"}), Huge),
    ?assertMatch(
        {[{result, #{cost := 0.25}}], [], _}, feed(reply(3, #{stopReason => ~"end_turn"}), Wide)
    ).

%% An agent that keeps the total of a session it took up again says so
%% before the first prompt. That part was counted before this agent started.
cost_again_test() ->
    Resuming = (start())#{session_id := ~"old"},
    {[], _, Loading} = initialized(Resuming, #{loadSession => true}),
    Usage = fun(Amount) ->
        update(#{sessionUpdate => usage_update, cost => #{amount => Amount, currency => ~"USD"}})
    end,
    {[], [], Told} = feed(Usage(2), Loading),
    {[{init, ~"old", _, _}], [], Loaded} = feed(reply(2, #{}), Told),
    {_, Busy} = shikisha_acp:user(~"go", Loaded),
    {[], [], Spent} = feed(Usage(2.5), Busy),
    ?assertMatch(
        {[{result, #{cost := 0.5}}], [], _}, feed(reply(3, #{stopReason => ~"end_turn"}), Spent)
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
    %% The answer has nothing in it, and some agents say so with a null.
    ?assertMatch({[{init, ~"old", ~"fake", ~""}], [], _}, feed(reply(2, #{}), Replayed)),
    {[{init, ~"old", ~"fake", ~""}], [], Loaded} = feed(reply(2, null), Replayed),
    {_, Busy} = shikisha_acp:user(~"go", Loaded),
    {[], [], Said} = feed(chunk(~"new"), Busy),
    {[{log, Lines}, {result, _}], [], _} = feed(reply(3, #{stopReason => ~"end_turn"}), Said),
    ?assertEqual(shikisha_proto:said(~"new"), Lines).

%% A prompt that comes while the agent takes the session up again waits
%% until it has, and an interrupt then stops that prompt and nothing else.
setup_first_test() ->
    Resuming = (start())#{session_id := ~"old"},
    _ = [
        begin
            {[], _, Opening} = initialized(Resuming, Can),
            {[], Waiting} = shikisha_acp:user(~"early", Opening),
            {[{init, ~"old", ~"fake", ~""}], Prompt, _} = feed(reply(2, #{}), Waiting),
            ?assertMatch(
                [
                    #{
                        ~"method" := ~"session/prompt",
                        ~"params" := #{
                            ~"sessionId" := ~"old", ~"prompt" := [#{~"text" := ~"early"}]
                        }
                    }
                ],
                sent(Prompt)
            ),
            {[{result, #{reason := ~"cancelled"}}], [], Stopped} = shikisha_acp:interrupt(Waiting),
            ?assertMatch({[{init, ~"old", _, _}], [], _}, feed(reply(2, #{}), Stopped))
        end
     || Can <- [#{loadSession => true}, #{sessionCapabilities => #{resume => #{}}}]
    ].

%% An agent that cannot take a session up again, or no longer has it, starts
%% a new one, and the log says so. The old one is not asked for again.
renew_test_() ->
    Resuming = (start())#{session_id := ~"old"},
    {[{noise, <<"this agent cannot", _/binary>>}], New, _} = initialized(Resuming, #{}),
    ?assertMatch([#{~"method" := ~"session/new"}], sent(New)),
    {[], _, Asked} = initialized(Resuming, #{sessionCapabilities => #{resume => #{}}}),
    [
        fun() ->
            {[{noise, <<"the agent did not", _/binary>>}], Again, Renewed} = feed(
                failure(2, Code, ~"no"), Asked
            ),
            ?assertMatch([#{~"id" := 3, ~"method" := ~"session/new"}], sent(Again)),
            {[{result, #{ok := false}}], [], Shut} = feed(failure(3, ~"sign in"), Renewed),
            {Retry, Retrying} = shikisha_acp:user(~"hi", Shut),
            ?assertMatch([#{~"id" := 4, ~"method" := ~"session/new"}], sent(Retry)),
            {[{init, ~"s2", ~"fake", ~""}], Prompt, _} = feed(
                reply(4, #{sessionId => ~"s2"}), Retrying
            ),
            ?assertMatch([#{~"id" := 5, ~"method" := ~"session/prompt"}], sent(Prompt))
        end
     || Code <- [-32002, -32601]
    ].

%% For any other reason the conversation is kept. The operator reads why,
%% and the next prompt asks for it again.
resume_error_test() ->
    Resuming = (start())#{session_id := ~"old"},
    {[], _, Asked} = initialized(Resuming, #{sessionCapabilities => #{resume => #{}}}),
    {[], Waiting} = shikisha_acp:user(~"first", Asked),
    {[{result, Result}], [], Shut} = feed(failure(2, ~"Authentication required"), Waiting),
    ?assertMatch(#{ok := false, turns := 0, reason := ~"Authentication required"}, Result),
    {Again, Retrying} = shikisha_acp:user(~"second", Shut),
    ?assertMatch(
        [#{~"id" := 3, ~"method" := ~"session/resume", ~"params" := #{~"sessionId" := ~"old"}}],
        sent(Again)
    ),
    {[{init, ~"old", _, _}], Prompt, _} = feed(reply(3, #{}), Retrying),
    ?assertMatch([#{~"params" := #{~"prompt" := [#{~"text" := ~"second"}]}}], sent(Prompt)).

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
    %% It answered `initialize` once, and is not asked that a second time.
    {Again, Retrying} = shikisha_acp:user(~"second", Shut),
    ?assertMatch([#{~"id" := 3, ~"method" := ~"session/new"}], sent(Again)),
    {[], [], _} = feed(chunk(~"x"), Retrying),

    {[{result, #{ok := false, reason := Version}}], [], Other} = feed(
        reply(1, #{protocolVersion => 2}), Opened
    ),
    ?assertEqual(~"the agent speaks another version of the protocol", Version),
    {Asked, _} = shikisha_acp:user(~"second", Other),
    ?assertMatch([#{~"method" := ~"initialize"}], sent(Asked)),
    _ = [
        ?assertMatch(
            {
                [
                    {result, #{
                        ok := false, reason := ~"the agent named no session that can be kept"
                    }}
                ],
                [],
                _
            },
            feed(reply(2, Named), Initialized)
        )
     || Named <- [
            #{},
            #{sessionId => 7},
            #{sessionId => ~""},
            #{sessionId => ~"two words"},
            #{sessionId => binary:copy(~"x", 257)}
        ]
    ],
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

%% Quota exhaustion is decoded from the error's structured fields first,
%% and from its message only when they are absent.
quota_test() ->
    Structured = failure(3, -31001, ~"Usage limit reached; reset in 95 hours", #{
        reason => ~"usage_limit"
    }),
    {[{result, Result}], _, _} = feed(Structured, busy()),
    ?assertMatch(#{ok := false, quota := true}, Result),
    %% The message alone, when no fields are given.
    {[{result, Fallback}], _, _} = feed(failure(3, -32603, ~"quota exceeded"), busy()),
    ?assertMatch(#{ok := false, quota := true}, Fallback),
    %% Fields present but not recognised say nothing, whatever the message.
    NoQuota = fun(Json) ->
        {[{result, R}], _, _} = feed(Json, busy()),
        ?assertNot(maps:is_key(quota, R))
    end,
    _ = [
        NoQuota(Json)
     || Json <- [
            failure(3, -31001, ~"quota exceeded", #{reason => ~"other"}),
            failure(3, -31001, ~"quota exceeded"),
            failure(3, -32000, ~"quota exceeded", #{reason => ~"usage_limit"}),
            failure(3, -32603, ~"401 unauthorized"),
            failure(3, -32603, ~"connection refused"),
            failure(3, -32603, ~"internal error")
        ]
    ],
    %% A call that is not the prompt decodes no quota, whatever it says.
    {_, Asked} = shikisha_acp:mode(~"ask", ready()),
    {[{noise, Noise}], [], _} = feed(Structured, Asked),
    ?assertMatch(<<"the agent did not change its mode: ", _/binary>>, Noise),
    %% A turn that went well carries no flag, and neither does the next.
    {[{result, Ok}], _, Idle} = feed(reply(3, #{stopReason => ~"end_turn"}), busy()),
    ?assertNot(maps:is_key(quota, Ok)),
    {_, Pushed} = shikisha_acp:user(~"two", Idle),
    {[{result, Next}], _, _} = feed(failure(4, -32603, ~"internal error"), Pushed),
    ?assertNot(maps:is_key(quota, Next)).

%% The whole message is matched, not the brief line shown: quota wording past
%% the first 200 bytes or on a later line still flags, and a veto word
%% anywhere in the message vetoes.
quota_whole_text_test() ->
    Padding = binary:copy(~"x", 250),
    Result = fun(Text) ->
        {[{result, R}], _, _} = feed(failure(3, -32603, Text), busy()),
        R
    end,
    ?assertMatch(#{ok := false, quota := true}, Result(<<Padding/binary, " quota exceeded">>)),
    ?assertMatch(#{ok := false, quota := true}, Result(~"something failed\nquota exceeded")),
    ?assertNot(
        maps:is_key(quota, Result(<<"quota exceeded ", Padding/binary, " but timeout">>))
    ).

%% A request names the call it is for and may say no more. What the call is
%% was told before.
permission_test() ->
    Busy = busy(),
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
            id := <<_, _/binary>>,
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
        ask(7, #{toolCallId => ~"t7"}, options()), busy()
    ),
    ?assertMatch(#{tool := ~"tool", input := Input} when map_size(Input) =:= 0, Request),
    {Allowed, _} = shikisha_acp:allow(Request, Asked),
    ?assertMatch([#{~"id" := 7}], sent(Allowed)),
    Kind = ask(8, #{toolCallId => ~"t8", kind => ~"execute"}, [option(~"once", allow_once)]),
    {[{permission, Kinded, _}], [], Only} = feed(Kind, busy()),
    ?assertMatch(#{tool := ~"execute"}, Kinded),
    {Denied, _} = shikisha_acp:deny(Kinded, ~"", Only),
    ?assertMatch(
        [#{~"id" := 8, ~"result" := #{~"outcome" := #{~"outcome" := ~"cancelled"}}}], sent(Denied)
    ).

%% The agent picks the id of a request and may use it again for another call
%% once it has its answer. The name an operator answers by is never used
%% twice, so an answer to what was read cannot reach what came after.
reuse_test() ->
    {[{permission, #{id := First} = Read, _}], [], Asked} = feed(
        ask(7, #{toolCallId => ~"a", title => ~"ls"}, options()), busy()
    ),
    {[{result, _}], [], Idle} = feed(reply(3, #{stopReason => ~"end_turn"}), Asked),
    {_, Again} = shikisha_acp:user(~"more", Idle),
    {[{permission, #{id := Second}, _}], [], Other} = feed(
        ask(7, #{toolCallId => ~"b", title => ~"rm"}, options()), Again
    ),
    ?assertNotEqual(First, Second),
    %% The name is never the agent's id, whatever that is.
    {[{permission, #{id := Third}, _}], [], _} = feed(
        ask(~"r7", #{toolCallId => ~"c"}, options()), Again
    ),
    ?assertNotEqual(~"r7", Third),
    ?assertEqual({[], Other}, shikisha_acp:allow(Read, Other)),
    ?assertEqual({[], Other}, shikisha_acp:deny(Read, ~"", Other)).

%% An id that is open twice has one answer, and it is no. Neither request
%% can be allowed after that.
twice_test() ->
    {[{permission, #{id := Key} = Read, _}], [], Asked} = feed(
        ask(7, #{toolCallId => ~"a"}, options()), busy()
    ),
    {Events, Out, Closed} = feed(ask(7, #{toolCallId => ~"b"}, options()), Asked),
    ?assertMatch([{cancel, Key}, {noise, _}], Events),
    ?assertMatch(
        [#{~"id" := 7, ~"result" := #{~"outcome" := #{~"optionId" := ~"no"}}}], sent(Out)
    ),
    ?assertEqual({[], Closed}, shikisha_acp:allow(Read, Closed)),
    %% The same digits as a string are another id.
    ?assertMatch(
        {[{permission, _, _}], [], _}, feed(ask(~"7", #{toolCallId => ~"c"}, options()), Asked)
    ).

%% What cannot be allowed for this once, has no id to answer, or comes when
%% no prompt is at work, is refused at once: with the agent's own no where it
%% offers one. Nothing is ever granted without an operator.
unanswerable_test_() ->
    Always = [option(~"always", allow_always), option(~"no", reject_once)],
    No = #{~"outcome" => ~"selected", ~"optionId" => ~"no"},
    Cancelled = #{~"outcome" => ~"cancelled"},
    [
        fun() ->
            {Events, Out, _} = feed(ask(Id, #{toolCallId => ~"t"}, Options), State),
            ?assertMatch([{noise, <<"the agent asked for something", _/binary>>}], Events),
            ?assertEqual(
                [#{~"jsonrpc" => ~"2.0", ~"id" => Id, ~"result" => #{~"outcome" => Outcome}}],
                sent(Out)
            )
        end
     || {Id, Options, State, Outcome} <- [
            {2, Always, busy(), No},
            {2, [], busy(), Cancelled},
            {2, [option(~"always", allow_always)], busy(), Cancelled},
            {2, options(), ready(), No},
            {~"", options(), busy(), No},
            {null, options(), busy(), No},
            {1.5, options(), busy(), No},
            {binary:copy(~"x", 257), options(), busy(), No},
            {65, options(), asked(64, busy()), No}
        ]
    ].

asked(0, State) ->
    State;
asked(Left, State) ->
    {[{permission, _, _}], [], Next} = feed(ask(Left, #{toolCallId => ~"t"}, options()), State),
    asked(Left - 1, Next).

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
    {[{permission, #{id := Seven}, _}], [], One} = feed(
        ask(7, #{toolCallId => ~"a"}, options()), busy()
    ),
    {[{permission, #{id := P} = Request, _}], [], Two} = feed(
        ask(~"p", #{toolCallId => ~"b"}, options()), One
    ),
    {Events, Out, Cancelled} = shikisha_acp:interrupt(Two),
    ?assertEqual(lists:sort([{cancel, Seven}, {cancel, P}]), Events),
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

%% One with a prompt at work, which is call number 3.
busy() ->
    {_, Busy} = shikisha_acp:user(~"go", ready()),
    Busy.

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
    failure(Id, -32000, Message).

failure(Id, Code, Message) ->
    #{jsonrpc => ~"2.0", id => Id, error => #{code => Code, message => Message}}.

failure(Id, Code, Message, Data) ->
    #{
        jsonrpc => ~"2.0",
        id => Id,
        error => #{code => Code, message => Message, data => Data}
    }.

options(Model) ->
    [#{id => ~"model", category => ~"model", type => ~"select", currentValue => Model}].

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

fed([Update | Updates], {_, _, State}) ->
    fed(Updates, feed(update(Update), State));
fed([], Step) ->
    Step.

%% The MCP servers of a conductor go with the call that opens its session,
%% in order, the configured one with an empty env and the daemon's own with
%% the socket, on new, resume and load alike.
mcp_test() ->
    Servers = [
        #{name => ~"kanpan", command => ~"/opt/kanpan", args => [~"mcp"], env => []},
        #{
            name => ~"shikisha",
            command => ~"/opt/shikisha",
            args => [~"mcp", ~"4"],
            env => [{~"SHIKISHA_SOCKET", ~"/run/sock"}]
        }
    ],
    Wire = [
        #{
            ~"name" => ~"kanpan",
            ~"command" => ~"/opt/kanpan",
            ~"args" => [~"mcp"],
            ~"env" => []
        },
        #{
            ~"name" => ~"shikisha",
            ~"command" => ~"/opt/shikisha",
            ~"args" => [~"mcp", ~"4"],
            ~"env" => [#{~"name" => ~"SHIKISHA_SOCKET", ~"value" => ~"/run/sock"}]
        }
    ],
    {[], Out, _} = initialized((start())#{mcp => Servers}, #{}),
    ?assertEqual(
        [
            #{
                ~"jsonrpc" => ~"2.0",
                ~"id" => 2,
                ~"method" => ~"session/new",
                ~"params" => #{~"cwd" => ~"/work", ~"mcpServers" => Wire}
            }
        ],
        sent(Out)
    ),

    Resuming = (start())#{session_id := ~"old", mcp => Servers},
    {[], Resume, _} = initialized(Resuming, #{
        sessionCapabilities => #{resume => #{}}, loadSession => true
    }),
    ?assertEqual(
        [
            #{
                ~"jsonrpc" => ~"2.0",
                ~"id" => 2,
                ~"method" => ~"session/resume",
                ~"params" => #{
                    ~"sessionId" => ~"old", ~"cwd" => ~"/work", ~"mcpServers" => Wire
                }
            }
        ],
        sent(Resume)
    ),

    {[], Load, _} = initialized(Resuming, #{loadSession => true}),
    ?assertEqual(
        [
            #{
                ~"jsonrpc" => ~"2.0",
                ~"id" => 2,
                ~"method" => ~"session/load",
                ~"params" => #{
                    ~"sessionId" => ~"old", ~"cwd" => ~"/work", ~"mcpServers" => Wire
                }
            }
        ],
        sent(Load)
    ).

%% The fake ACP agent itself, driven over a port the way the session drives
%% it: its quota prompt comes back as a flagged result.
fake_quota_test_() ->
    [{timeout, 60, fun fake_quota/0}].

fake_quota() ->
    Trapped = process_flag(trap_exit, true),
    Fake = filename:join([filename:dirname(code:which(?MODULE)), "shikisha_SUITE_data", "fake_acp"]),
    Port = open_port(
        {spawn_executable, os:find_executable("escript")},
        [{args, [Fake | shikisha_acp:args(start())]}, {line, 65536}, binary, exit_status]
    ),
    try
        {Out, Opened} = shikisha_acp:open(start()),
        true = port_command(Port, Out),
        {Waiting, Queued} = shikisha_acp:user(~"quota", Opened),
        true = port_command(Port, Waiting),
        {Events, _} = pump(Port, [], Queued, []),
        ?assertMatch({init, _, _, _}, hd(Events)),
        [Result] = [Event || Event = {result, _} <- Events],
        ?assertMatch({result, #{ok := false, quota := true}}, Result)
    after
        try
            port_close(Port)
        catch
            error:badarg -> true
        end,
        drain(Port),
        process_flag(trap_exit, Trapped)
    end.

%% The lines the fake writes, decoded as the session decodes them, until the
%% turn's result; each answer goes back to the port as it comes.
pump(Port, Buffer, State, Events) ->
    receive
        {Port, {data, {noeol, Chunk}}} ->
            pump(Port, [Buffer, Chunk], State, Events);
        {Port, {data, {eol, Chunk}}} ->
            {More, Written, Next} = shikisha_acp:decode(iolist_to_binary([Buffer, Chunk]), State),
            true = port_command(Port, Written),
            All = Events ++ More,
            case [Result || Result = {result, _} <- All] of
                [] -> pump(Port, [], Next, All);
                _ -> {All, Next}
            end;
        {Port, {exit_status, Status}} ->
            error({fake_exited, Status, Events});
        {'EXIT', Port, Reason} ->
            error({fake_down, Reason, Events})
    after 20000 ->
        error({fake_timeout, Events})
    end.

%% Consume every message the closed port still owes this process, so the
%% next test running in it sees an empty mailbox.
drain(Port) ->
    receive
        {'EXIT', Port, _} -> drain(Port);
        {Port, _} -> drain(Port)
    after 500 -> true
    end.
