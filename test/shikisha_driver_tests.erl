-module(shikisha_driver_tests).

-include_lib("eunit/include/eunit.hrl").

agents_test() ->
    ?assertEqual([claude, opencode, vibe, pi], shikisha_driver:agents()),
    ?assertEqual(shikisha_claude, shikisha_driver:module(claude)),
    ?assertEqual(shikisha_acp, shikisha_driver:module(opencode)),
    ?assertEqual(shikisha_acp, shikisha_driver:module(vibe)),
    ?assertEqual(shikisha_pi, shikisha_driver:module(pi)),
    ?assertEqual(
        lists:usort([shikisha_driver:module(Agent) || Agent <- shikisha_driver:agents()]),
        lists:sort(shikisha_driver:modules())
    ).

%% A name from a peer is an atom, one from the sessions file a binary. Any
%% other is no agent, and none is ever made into an atom.
agent_test_() ->
    [
        ?_assertEqual({ok, vibe}, shikisha_driver:agent(vibe)),
        ?_assertEqual({ok, opencode}, shikisha_driver:agent(~"opencode")),
        ?_assertEqual(error, shikisha_driver:agent(~"shikisha_claude")),
        ?_assertEqual(error, shikisha_driver:agent(shikisha_acp)),
        ?_assertEqual(error, shikisha_driver:agent("claude")),
        ?_assertEqual(error, shikisha_driver:agent(#{})),
        ?_assertEqual(shikisha_proto:modes(), shikisha_driver:modes(claude)),
        ?_assertEqual([], shikisha_driver:modes(opencode)),
        ?_assertEqual([~"accept-edits", ~"ask", ~"smart-approve"], shikisha_driver:modes(vibe)),
        ?_assertEqual(
            [~"accept-edits", ~"ask", ~"smart-approve"], shikisha_driver:modes(~"vibe")
        ),
        ?_assertEqual([~"ask"], shikisha_driver:modes(pi)),
        ?_assertEqual([], shikisha_driver:modes(~"nobody")),
        ?_assertEqual(["opencode", "acp"], shikisha_driver:command(opencode)),
        ?_assertEqual(["vibe-acp"], shikisha_driver:command(vibe)),
        ?_assertEqual(["claude"], shikisha_driver:command(claude)),
        ?_assertEqual(["pi"], shikisha_driver:command(pi))
    ].

%% Claude takes the name of any model. Another agent takes only the models
%% listed for it in the app env, none by default: it could be switched to a
%% model served outside the providers the operator chose.
models_test() ->
    ?assertEqual(any, shikisha_driver:models(claude)),
    ?assertEqual([], shikisha_driver:models(opencode)),
    ?assertEqual([], shikisha_driver:models(pi)),
    ?assertEqual(~"haiku", shikisha_driver:model(claude, ~"haiku")),
    ?assertEqual(~"", shikisha_driver:model(opencode, ~"berget/flash")),
    application:set_env(shikisha, models, #{opencode => [~"berget/flash", 7], vibe => none}),
    try
        ?assertEqual([~"berget/flash"], shikisha_driver:models(opencode)),
        ?assertEqual([], shikisha_driver:models(vibe)),
        ?assertEqual(~"berget/flash", shikisha_driver:model(opencode, ~"berget/flash")),
        ?assertEqual(~"", shikisha_driver:model(opencode, ~"opencode/free")),
        ?assertEqual(~"", shikisha_driver:model(vibe, ~"berget/flash")),
        ?assertEqual(~"", shikisha_driver:model(opencode, 7))
    after
        application:unset_env(shikisha, models)
    end.

listed_test_() ->
    [
        ?_assertEqual(
            [~"berget/zai-org/GLM-5.3-Flash", ~"mistral-5-0-flash"],
            shikisha_driver:listed("berget/zai-org/GLM-5.3-Flash, mistral-5-0-flash")
        ),
        ?_assertEqual([~"a", ~"b"], shikisha_driver:listed(" a\tb ,, ")),
        ?_assertEqual([], shikisha_driver:listed("")),
        ?_assertEqual([~"ok"], shikisha_driver:listed("--yolo,ok")),
        ?_assertEqual([], shikisha_driver:listed([97, 7, 98])),
        ?_assertEqual([], shikisha_driver:listed(binary_to_list(binary:copy(~"m", 257)))),
        ?_assertEqual([], shikisha_driver:listed([16#110000]))
    ].

%% No agent has a mode an operator may pick that answers requests by itself.
modes_test_() ->
    [
        ?_assertEqual(
            [],
            [Mode || Mode <- shikisha_driver:modes(Agent), lists:member(Mode, skipping())]
        )
     || Agent <- shikisha_driver:agents()
    ].

%% Only `claude` goes back to the mode it reported: any other agent is asked
%% for the mode the operator picked. A new driver needs a clause here.
follows_test_() ->
    [
        ?_assertEqual(Module =:= shikisha_claude, Module:follows())
     || Module <- shikisha_driver:modules()
    ].

%% A request for permission becomes an event and nothing is written back: no
%% driver answers one by itself. A new driver needs a clause in `asking/1`.
never_grants_test_() ->
    [
        fun() ->
            {Line, State} = asking(Module),
            {Events, Out, _} = Module:decode(Line, State),
            ?assertMatch([{permission, #{id := <<_, _/binary>>}, _}], Events),
            ?assertEqual(<<>>, iolist_to_binary(Out))
        end
     || Module <- shikisha_driver:modules()
    ].

skipping() ->
    [~"bypassPermissions", ~"dontAsk", ~"auto-approve", ~"yolo"].

asking(shikisha_claude) ->
    {_, State} = shikisha_claude:open(start()),
    Line = json:encode(#{
        type => control_request,
        request_id => ~"r",
        request => #{subtype => can_use_tool, tool_name => ~"Bash", input => #{command => ~"ls"}}
    }),
    {iolist_to_binary(Line), State};
asking(shikisha_acp) ->
    {_, Opened} = shikisha_acp:open(start()),
    Feed = fun(Json, State) ->
        {_, _, Next} = shikisha_acp:decode(iolist_to_binary(json:encode(Json)), State),
        Next
    end,
    Initialized = Feed(#{id => 1, result => #{protocolVersion => 1}}, Opened),
    Ready = Feed(#{id => 2, result => #{sessionId => ~"s"}}, Initialized),
    {_, Busy} = shikisha_acp:user(~"go", Ready),
    Line = json:encode(#{
        jsonrpc => ~"2.0",
        id => ~"r",
        method => ~"session/request_permission",
        params => #{
            toolCall => #{toolCallId => ~"t", rawInput => #{command => ~"ls"}},
            options => [
                #{optionId => ~"always", kind => allow_always},
                #{optionId => ~"once", kind => allow_once}
            ]
        }
    }),
    {iolist_to_binary(Line), Busy};
asking(shikisha_pi) ->
    {_, Opened} = shikisha_pi:open(start()),
    {_, Busy} = shikisha_pi:user(~"go", shikisha_pi_tests:ready(Opened)),
    Line = json:encode(#{
        type => extension_ui_request,
        id => ~"r",
        method => confirm,
        title => ~"shikisha-gate",
        message => iolist_to_binary(json:encode(#{tool => bash, input => #{command => ~"ls"}}))
    }),
    {iolist_to_binary(Line), Busy}.

start() ->
    #{cwd => ~"/work", session_id => undefined, model => ~"", mode => undefined, args => []}.
