-module(shikisha_mcp_tests).

-include_lib("eunit/include/eunit.hrl").

%% Only a conductor's session is given the server, and only by a daemon that
%% knows its escript and socket.
servers_test() ->
    _ = application:load(shikisha),
    ok = application:unset_env(shikisha, escript),
    ok = application:set_env(shikisha, socket, "/run/sock"),
    try
        ?assertEqual([], shikisha_mcp:servers(4)),
        ok = application:set_env(shikisha, escript, "/opt/shikisha"),
        ?assertEqual([], shikisha_mcp:servers(none)),
        ?assertEqual(
            [
                #{
                    name => ~"shikisha",
                    command => ~"/opt/shikisha",
                    args => [~"mcp", ~"4"],
                    env => [{~"SHIKISHA_SOCKET", ~"/run/sock"}]
                }
            ],
            shikisha_mcp:servers(4)
        )
    after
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
