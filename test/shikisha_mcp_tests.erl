-module(shikisha_mcp_tests).

-include_lib("eunit/include/eunit.hrl").

%% A conductor's ACP session gets the operator's configured servers in order
%% before the daemon's own server, which needs its escript and socket. No
%% other session gets configured servers.
servers_test() ->
    _ = application:load(shikisha),
    ok = application:set_env(shikisha, escript, "/opt/shikisha"),
    ok = application:set_env(shikisha, socket, "/run/sock"),
    Configured = [
        #{name => ~"kanpan", command => ~"/opt/kanpan", args => [~"mcp"], env => []},
        #{name => ~"other", command => ~"/opt/other", args => [], env => []}
    ],
    ok = application:set_env(shikisha, mcp_servers, Configured),
    Own = #{
        name => ~"shikisha",
        command => ~"/opt/shikisha",
        args => [~"mcp", ~"4"],
        env => [{~"SHIKISHA_SOCKET", ~"/run/sock"}]
    },
    Acp = [
        Agent
     || Agent <- shikisha_driver:agents(), shikisha_driver:module(Agent) =:= shikisha_acp
    ],
    Others = [Agent || Agent <- shikisha_driver:agents(), not lists:member(Agent, Acp)],
    try
        ?assert(lists:member(opencode, Acp)),
        ?assert(lists:member(vibe, Acp)),
        ?assert(lists:member(claude, Others)),
        ?assert(lists:member(pi, Others)),
        [?assertEqual(Configured ++ [Own], shikisha_mcp:servers(4, Agent)) || Agent <- Acp],
        [?assertEqual([Own], shikisha_mcp:servers(4, Agent)) || Agent <- Others],
        [?assertEqual([], shikisha_mcp:servers(none, Agent)) || Agent <- Acp ++ Others]
    after
        ok = application:unset_env(shikisha, mcp_servers),
        ok = application:unset_env(shikisha, escript),
        ok = application:unset_env(shikisha, socket)
    end.

%% Configured servers stay when the escript or the socket is missing; only
%% the daemon's own server is left out.
servers_without_own_test() ->
    _ = application:load(shikisha),
    ok = application:unset_env(shikisha, escript),
    ok = application:unset_env(shikisha, socket),
    Configured = [
        #{name => ~"kanpan", command => ~"/opt/kanpan", args => [~"mcp"], env => []}
    ],
    ok = application:set_env(shikisha, mcp_servers, Configured),
    try
        ?assertEqual(Configured, shikisha_mcp:servers(4, vibe)),
        ok = application:set_env(shikisha, socket, "/run/sock"),
        ?assertEqual(Configured, shikisha_mcp:servers(4, vibe)),
        ok = application:set_env(shikisha, escript, "/opt/shikisha"),
        ok = application:unset_env(shikisha, socket),
        ?assertEqual(Configured, shikisha_mcp:servers(4, vibe)),
        ?assertEqual([], shikisha_mcp:servers(4, claude))
    after
        ok = application:unset_env(shikisha, mcp_servers),
        ok = application:unset_env(shikisha, escript),
        ok = application:unset_env(shikisha, socket)
    end.

%% The environment is read again on every call.
servers_reread_test() ->
    _ = application:load(shikisha),
    ok = application:set_env(shikisha, escript, "/opt/shikisha"),
    ok = application:set_env(shikisha, socket, "/run/sock"),
    First = [#{name => ~"one", command => ~"/opt/one", args => [], env => []}],
    Second = [#{name => ~"two", command => ~"/opt/two", args => [~"mcp"], env => []}],
    ok = application:set_env(shikisha, mcp_servers, First),
    try
        ?assertMatch([#{name := ~"one"} | _], shikisha_mcp:servers(4, opencode)),
        ok = application:set_env(shikisha, mcp_servers, Second),
        ?assertMatch([#{name := ~"two"} | _], shikisha_mcp:servers(4, opencode)),
        ok = application:unset_env(shikisha, mcp_servers),
        ?assertMatch([#{name := ~"shikisha"}], shikisha_mcp:servers(4, opencode))
    after
        ok = application:unset_env(shikisha, mcp_servers),
        ok = application:unset_env(shikisha, escript),
        ok = application:unset_env(shikisha, socket)
    end.

%% Malformed env values and entries that break the runtime rules are dropped
%% without a crash, leaving the valid ones in order.
servers_filtered_test() ->
    _ = application:load(shikisha),
    ok = application:set_env(shikisha, escript, "/opt/shikisha"),
    ok = application:set_env(shikisha, socket, "/run/sock"),
    Good = #{name => ~"good", command => ~"/opt/good", args => [~"mcp"], env => []},
    Bad = [
        ~"not a server",
        7,
        #{},
        #{name => ~"missing", args => [], env => []},
        #{name => ~"relative", command => ~"opt/x", args => [], env => []},
        #{name => ~"bad-args", command => ~"/opt/x", args => ~"mcp", env => []},
        #{name => <<"bad", 255>>, command => ~"/opt/x", args => [], env => []},
        #{name => ~"bad-command", command => <<"/opt/", 255>>, args => [], env => []},
        #{name => ~"bad-arg", command => ~"/opt/x", args => [<<255>>], env => []},
        #{name => ~"with-env", command => ~"/opt/x", args => [], env => [{~"K", ~"V"}]},
        #{name => ~"shikisha", command => ~"/opt/x", args => [], env => []}
    ],
    try
        ok = application:set_env(shikisha, mcp_servers, ~"no"),
        ?assertMatch([#{name := ~"shikisha"}], shikisha_mcp:servers(4, vibe)),
        ok = application:set_env(shikisha, mcp_servers, #{a => 1}),
        ?assertMatch([#{name := ~"shikisha"}], shikisha_mcp:servers(4, vibe)),
        ok = application:unset_env(shikisha, mcp_servers),
        ?assertMatch([#{name := ~"shikisha"}], shikisha_mcp:servers(4, vibe)),
        ok = application:set_env(shikisha, mcp_servers, not_a_list),
        ?assertMatch([#{name := ~"shikisha"}], shikisha_mcp:servers(4, vibe)),
        ok = application:set_env(shikisha, mcp_servers, improper(Good)),
        ?assertMatch([#{name := ~"shikisha"}], shikisha_mcp:servers(4, vibe)),
        ok = application:set_env(shikisha, mcp_servers, Bad ++ [Good | Bad]),
        ?assertMatch(
            [#{name := ~"good"}, #{name := ~"shikisha"}],
            shikisha_mcp:servers(4, vibe)
        )
    after
        ok = application:unset_env(shikisha, mcp_servers),
        ok = application:unset_env(shikisha, escript),
        ok = application:unset_env(shikisha, socket)
    end.

%% No tool answers a permission request or decides at a gate.
tools_test() ->
    #{tools := Tools} = shikisha_mcp:server(),
    Names = lists:sort([Tool:name() || Tool <- Tools]),
    ?assertEqual(
        [
            ~"close",
            ~"flow_file",
            ~"flows",
            ~"forget",
            ~"log",
            ~"notes",
            ~"open",
            ~"remember",
            ~"request",
            ~"send",
            ~"sessions",
            ~"title"
        ],
        Names
    ).

arguments_test() ->
    ?assertEqual({ok, 3}, shikisha_mcp:session(#{~"session" => 3})),
    [?assertMatch({error, _}, shikisha_mcp:session(#{~"session" => Bad})) || Bad <- [0, ~"3", 3.0]],
    ?assertMatch({error, _}, shikisha_mcp:session(#{})),
    ?assertEqual({ok, ~"hi"}, shikisha_mcp:text(~"text", #{~"text" => ~"hi"})),
    ?assertMatch({error, _}, shikisha_mcp:text(~"text", #{~"text" => ~""})),
    ?assertMatch({error, _}, shikisha_mcp:text(~"text", #{~"text" => 1})).

%% An improper list holding Head, built as external term format so that the
%% test does not write an improper list literal.
improper(Head) ->
    <<131, HeadTerm/binary>> = term_to_binary(Head),
    <<131, TailTerm/binary>> = term_to_binary(not_a_list),
    binary_to_term(<<131, 108, 0, 0, 0, 1, HeadTerm/binary, TailTerm/binary>>).
