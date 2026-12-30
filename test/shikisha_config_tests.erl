-module(shikisha_config_tests).

-include_lib("eunit/include/eunit.hrl").

-define(DEEP, ~"berget/deepseek-ai/DeepSeek-V4.1-Flash-1214").
-define(KIMI, ~"berget/moonshotai/Kimi-K3.1-Pro").

role_test_() ->
    [
        ?_assertEqual({ok, #{agent => vibe, model => <<>>}}, shikisha_config:role(vibe)),
        ?_assertEqual({ok, #{agent => vibe, model => <<>>}}, shikisha_config:role(~"vibe")),
        ?_assertEqual(
            {ok, #{agent => opencode, model => ?DEEP}},
            shikisha_config:role(<<"opencode:", ?DEEP/binary>>)
        ),
        ?_assertEqual(error, shikisha_config:role(~"gpt:x")),
        ?_assertEqual(error, shikisha_config:role(~"opencode:--yolo")),
        ?_assertEqual(error, shikisha_config:role(~"opencode:a b")),
        ?_assertEqual(error, shikisha_config:role(shikisha_acp)),
        ?_assertEqual(error, shikisha_config:role(7))
    ].

%% A model is of the family its name says, whoever serves it; a role on its
%% agent's own model is of the agent's family.
family_test_() ->
    Family = fun(Agent, Model) -> shikisha_config:family(#{agent => Agent, model => Model}) end,
    [
        ?_assertEqual(~"deepseek", Family(opencode, ?DEEP)),
        ?_assertEqual(~"deepseek", Family(vibe, ~"deepseek-v4-1-flash-1017")),
        ?_assertEqual(~"glm", Family(vibe, ~"zai-glm-5-3")),
        ?_assertEqual(~"mistral", Family(opencode, ~"berget/mistralai/Mistral-Small-3.2-24B")),
        ?_assertEqual(~"kimi", Family(opencode, ?KIMI)),
        ?_assertEqual(~"claude", Family(claude, ~"opus")),
        ?_assertEqual(~"mystery-1", Family(opencode, ~"Mystery-1")),
        ?_assertEqual(~"mistral", Family(vibe, <<>>)),
        ?_assertEqual(~"kimi", Family(opencode, <<>>))
    ].

decode_test() ->
    Json = json:encode(#{
        models => #{opencode => [?KIMI, ~"--flag", 7], gpt => [~"x"]},
        families => #{~"Mystery" => ~"mistral"},
        flows => #{
            small => #{
                author => <<"opencode:", ?DEEP/binary>>, reviewer => ~"vibe:mistral-medium-latest"
            },
            large => #{author => <<"opencode:", ?KIMI/binary>>, reviewer => ~"vibe"},
            medium => #{author => ~"vibe:mystery-1", reviewer => ~"vibe"},
            plan => #{author => ~"gpt", reviewer => ~"vibe"},
            huge => #{author => ~"vibe", reviewer => ~"opencode"}
        },
        conductor => ~"vibe:mistral-medium-latest"
    }),
    {ok, Config, Skipped} = shikisha_config:decode(iolist_to_binary(Json)),
    ?assertEqual([~"medium", ~"plan"], lists:sort(Skipped)),
    #{models := Models, flows := Flows, conductor := Conductor} = Config,
    ?assertEqual(#{opencode => [?KIMI]}, Models),
    ?assertEqual([large, small], lists:sort(maps:keys(Flows))),
    ?assertEqual(
        #{
            author => #{agent => opencode, model => ?DEEP},
            reviewer => #{agent => vibe, model => ~"mistral-medium-latest"}
        },
        maps:get(small, Flows)
    ),
    ?assertEqual(#{agent => vibe, model => ~"mistral-medium-latest"}, Conductor),
    ?assertEqual({error, not_json}, shikisha_config:decode(~"{")),
    ?assertEqual({error, not_an_object}, shikisha_config:decode(~"[1]")),
    ?assertMatch({ok, #{flows := #{}, conductor := none}, []}, shikisha_config:decode(~"{}")),
    ?assertMatch({ok, _, [~"conductor"]}, shikisha_config:decode(~"{\"conductor\": \"gpt\"}")).

sandbox_test() ->
    ?assertMatch(
        {ok, #{sandbox := #{agents := [], allow := []}}, []}, shikisha_config:decode(~"{}")
    ),
    {ok, #{sandbox := Sandbox}, []} = shikisha_config:decode(
        ~"""
        {"sandbox": {"agents": ["pi", "nobody", 3], "allow": ["edit", "bash", "everything"]}}
        """
    ),
    ?assertEqual(#{agents => [pi], allow => [~"bash", ~"edit"]}, Sandbox),
    ?assertMatch(
        {ok, #{sandbox := #{agents := [], allow := []}}, []},
        shikisha_config:decode(~"{\"sandbox\": {\"agents\": \"pi\", \"allow\": true}}")
    ).

%% The command that tells the operator what waits is a program by its full
%% path and text arguments; anything else is left out and named.
notify_test() ->
    ?assertMatch({ok, #{notify := none}, []}, shikisha_config:decode(~"{}")),
    ?assertEqual(
        {ok, ["/usr/bin/notify-send", "-a", "shikisha"]},
        notified(~"{\"notify\": [\"/usr/bin/notify-send\", \"-a\", \"shikisha\"]}")
    ),
    [
        ?assertEqual({skipped, [~"notify"]}, notified(Json))
     || Json <- [
            ~"{\"notify\": [\"notify-send\"]}",
            ~"{\"notify\": []}",
            ~"{\"notify\": \"/usr/bin/notify-send\"}",
            ~"{\"notify\": [\"/usr/bin/x\", 3]}",
            ~"{\"notify\": [\"/usr/bin/x\", \"\"]}"
        ]
    ].

notified(Json) ->
    case shikisha_config:decode(Json) of
        {ok, #{notify := Notify}, []} -> {ok, Notify};
        {ok, _, Skipped} -> {skipped, Skipped}
    end.

%% MCP servers the operator lists for a conductor: decoded in file order, each
%% with an empty env, and any entry that breaks the rules left out and named.
mcp_test() ->
    ?assertMatch({ok, #{mcp := []}, []}, shikisha_config:decode(~"{}")),
    ?assertMatch({ok, #{mcp := []}, []}, shikisha_config:decode(~"{\"mcp\": null}")),
    ?assertMatch({ok, #{mcp := []}, []}, shikisha_config:decode(~"{\"mcp\": []}")),
    ?assertEqual(
        {servers,
            [
                #{name => ~"kanpan", command => ~"/opt/kanpan", args => [~"mcp"], env => []},
                #{name => ~"other-2", command => ~"/usr/local/bin/other", args => [], env => []}
            ],
            []},
        served(#{
            ~"mcp" => [
                entry(~"kanpan", ~"/opt/kanpan", [~"mcp"]),
                entry(~"other-2", ~"/usr/local/bin/other", [])
            ]
        })
    ),
    %% Not a list, or more than eight entries: the whole key is refused.
    ?assertEqual({servers, [], [~"mcp"]}, served(#{~"mcp" => #{~"name" => ~"kanpan"}})),
    ?assertEqual({servers, [], [~"mcp"]}, served(#{~"mcp" => ~"kanpan"})),
    Nine = [
        entry(<<"s", (integer_to_binary(N))/binary>>, ~"/opt/s", [])
     || N <- lists:seq(1, 9)
    ],
    ?assertEqual({servers, [], [~"mcp"]}, served(#{~"mcp" => Nine})),
    %% Exactly eight entries are accepted, in order, with nothing skipped.
    Eight = [
        entry(<<"s", (integer_to_binary(N))/binary>>, ~"/opt/s", [])
     || N <- lists:seq(1, 8)
    ],
    ?assertEqual(
        {servers,
            [
                #{
                    name => <<"s", (integer_to_binary(N))/binary>>,
                    command => ~"/opt/s",
                    args => [],
                    env => []
                }
             || N <- lists:seq(1, 8)
            ],
            []},
        served(#{~"mcp" => Eight})
    ),
    %% The exact byte bounds of one entry are accepted.
    Name64 = binary:copy(~"a", 64),
    Command4096 = <<"/", (binary:copy(~"a", 4095))/binary>>,
    Arg4096 = binary:copy(~"a", 4096),
    Args16 = lists:duplicate(16, ~"a"),
    Args16With = lists:duplicate(15, ~"a") ++ [Arg4096],
    ?assertEqual(
        {servers,
            [
                #{name => Name64, command => Command4096, args => Args16With, env => []}
            ],
            []},
        served(#{
            ~"mcp" => [entry(Name64, Command4096, Args16With)]
        })
    ),
    ?assertEqual(
        {servers,
            [
                #{name => ~"kanpan", command => ~"/opt/kanpan", args => Args16, env => []}
            ],
            []},
        served(#{~"mcp" => [entry(~"kanpan", ~"/opt/kanpan", Args16)]})
    ),
    %% An entry with anything wrong is skipped on its own, named by its name
    %% when that name is valid, else "mcp".
    Bad = [
        {
            #{
                ~"name" => ~"kanpan",
                ~"command" => ~"/opt/kanpan",
                ~"args" => [],
                ~"env" => []
            },
            ~"mcp: kanpan"
        },
        {#{~"name" => ~"kanpan", ~"command" => ~"/opt/kanpan"}, ~"mcp: kanpan"},
        {#{~"name" => ~"kanpan", ~"command" => ~"opt/kanpan", ~"args" => []}, ~"mcp: kanpan"},
        {#{~"name" => ~"kanpan", ~"command" => ~"/", ~"args" => []}, ~"mcp: kanpan"},
        {#{~"name" => ~"kanpan", ~"command" => ~"/opt/", ~"args" => []}, ~"mcp: kanpan"},
        {
            #{~"name" => ~"kanpan", ~"command" => <<"/opt/kan", 1, "pan">>, ~"args" => []},
            ~"mcp: kanpan"
        },
        {
            #{~"name" => ~"kanpan", ~"command" => <<"/opt/kan", 127, "pan">>, ~"args" => []},
            ~"mcp: kanpan"
        },
        {
            #{~"name" => ~"kanpan", ~"command" => ~"/opt/kanpan", ~"args" => [~"mcp", 3]},
            ~"mcp: kanpan"
        },
        {#{~"name" => ~"kanpan", ~"command" => ~"/opt/kanpan", ~"args" => ~"mcp"}, ~"mcp: kanpan"},
        {#{~"name" => ~"kanpan", ~"command" => ~"/opt/kanpan", ~"args" => [<<0>>]}, ~"mcp: kanpan"},
        {#{~"name" => ~"shikisha", ~"command" => ~"/opt/kanpan", ~"args" => []}, ~"mcp: shikisha"},
        {#{~"name" => ~"Kanpan", ~"command" => ~"/opt/kanpan", ~"args" => []}, ~"mcp"},
        {#{~"name" => ~"-kanpan", ~"command" => ~"/opt/kanpan", ~"args" => []}, ~"mcp"},
        {#{~"name" => ~"kan pan", ~"command" => ~"/opt/kanpan", ~"args" => []}, ~"mcp"},
        {#{~"name" => binary:copy(~"a", 65), ~"command" => ~"/opt/kanpan", ~"args" => []}, ~"mcp"},
        {
            #{~"name" => ~"kanpan", ~"command" => binary:copy(~"/a", 2049), ~"args" => []},
            ~"mcp: kanpan"
        },
        {
            #{
                ~"name" => ~"kanpan",
                ~"command" => ~"/opt/kanpan",
                ~"args" => [binary:copy(~"a", 4097)]
            },
            ~"mcp: kanpan"
        },
        {
            #{
                ~"name" => ~"kanpan",
                ~"command" => ~"/opt/kanpan",
                ~"args" => lists:duplicate(17, ~"a")
            },
            ~"mcp: kanpan"
        },
        {~"kanpan", ~"mcp"},
        {#{~"command" => ~"/opt/kanpan", ~"args" => []}, ~"mcp"}
    ],
    [
        ?assertEqual({servers, [], [Expected]}, served(#{~"mcp" => [Json]}))
     || {Json, Expected} <- Bad
    ],
    %% A later duplicate name is skipped; the first is kept.
    ?assertEqual(
        {servers, [#{name => ~"kanpan", command => ~"/opt/kanpan", args => [], env => []}], [
            ~"mcp: kanpan"
        ]},
        served(#{
            ~"mcp" => [
                entry(~"kanpan", ~"/opt/kanpan", []),
                entry(~"kanpan", ~"/usr/bin/other", [])
            ]
        })
    ).

served(Json) ->
    {ok, #{mcp := Servers}, Skipped} = shikisha_config:decode(iolist_to_binary(json:encode(Json))),
    {servers, Servers, Skipped}.

entry(Name, Command, Args) ->
    #{~"name" => Name, ~"command" => Command, ~"args" => Args}.

%% The one validator both the file and the stored env list go through.
mcp_entry_test_() ->
    Good = #{name => ~"kanpan", command => ~"/opt/kanpan", args => [~"mcp"], env => []},
    %% The improper list ["a" | "b"], built from the external term format
    %% because a list literal with a binary tail is not a well-typed term.
    Improper = binary_to_term(
        <<131, 108, 0, 0, 0, 1, 109, 0, 0, 0, 1, $a, 109, 0, 0, 0, 1, $b>>
    ),
    [
        ?_assertEqual({ok, Good}, shikisha_config:mcp_entry(Good)),
        ?_assertEqual(
            {ok, #{name => ~"kanpan", command => ~"/opt/kanpan", args => [], env => []}},
            shikisha_config:mcp_entry(#{
                name => ~"kanpan", command => ~"/opt/kanpan", args => [], env => []
            })
        ),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{name => <<16#ff>>})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{command => <<"/opt/", 16#ff>>})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{args => [<<16#ff>>]})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{env => [{~"A", ~"B"}]})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{name => ~"shikisha"})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{command => ~"opt/kanpan"})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{args => [3]})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{args => ~"mcp"})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{args => [<<0>>]})),
        ?_assertEqual(
            error, shikisha_config:mcp_entry(Good#{args => lists:duplicate(17, ~"a")})
        ),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{command => <<"/opt/", 127>>})),
        ?_assertEqual(error, shikisha_config:mcp_entry(~"/opt/kanpan")),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{name => ~"-kanpan"})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{name => binary:copy(~"a", 65)})),
        ?_assertEqual(error, shikisha_config:mcp_entry(Good#{args => Improper})),
        %% The exact bounds are accepted.
        ?_assertEqual(
            {ok, Good#{name => binary:copy(~"a", 64)}},
            shikisha_config:mcp_entry(Good#{name => binary:copy(~"a", 64)})
        ),
        ?_assertEqual(
            {ok, Good#{command => <<"/", (binary:copy(~"a", 4095))/binary>>}},
            shikisha_config:mcp_entry(Good#{command => <<"/", (binary:copy(~"a", 4095))/binary>>})
        ),
        ?_assertEqual(
            {ok, Good#{args => [binary:copy(~"a", 4096)]}},
            shikisha_config:mcp_entry(Good#{args => [binary:copy(~"a", 4096)]})
        ),
        ?_assertEqual(
            {ok, Good#{args => lists:duplicate(16, ~"a")}},
            shikisha_config:mcp_entry(Good#{args => lists:duplicate(16, ~"a")})
        )
    ].

%% Standing orders are read with the rest of the file; one that is wrong is
%% left out and named, and what is taken reaches the flows.
orders_test() ->
    _ = application:load(shikisha),
    {{Y, M, D}, _} = calendar:system_time_to_universal_time(
        erlang:system_time(second) + 3 * 86400, second
    ),
    Until = iolist_to_binary(io_lib:format("~4..0B-~2..0B-~2..0B", [Y, M, D])),
    Json = json:encode(#{
        orders => [
            #{name => ~"own", repos => [~"/w/shikisha"], kinds => [~"build"], until => Until},
            #{name => ~"old", repos => [~"/w/kanpan"], kinds => [~"build"], until => ~"2020-01-01"}
        ]
    }),
    {ok, Config, [~"orders: old"]} = shikisha_config:decode(iolist_to_binary(Json)),
    ?assertMatch(#{orders := [#{name := ~"own", sizes := [small], protect := []}]}, Config),
    ?assertMatch({ok, #{orders := []}, []}, shikisha_config:decode(~"{}")),
    try
        ok = shikisha_config:take(Config),
        ?assertMatch([#{name := ~"own"}], shikisha_orders:current()),
        %% A config file that is gone revokes every order.
        ok = shikisha_config:load(~"/nonexistent/shikisha/config.json"),
        ?assertEqual([], shikisha_orders:current())
    after
        application:unset_env(shikisha, orders),
        application:unset_env(shikisha, mcp_servers)
    end.

%% What the file sets takes effect, and a model it names in a pair may be
%% given to that agent as well as those it lists.
take_test() ->
    _ = application:load(shikisha),
    Json = json:encode(#{
        models => #{vibe => [~"mistral-large-4-0"]},
        flows => #{
            small => #{
                author => <<"opencode:", ?DEEP/binary>>, reviewer => ~"vibe:mistral-medium-latest"
            }
        },
        conductor => ~"vibe:mistral-small"
    }),
    {ok, Config, []} = shikisha_config:decode(iolist_to_binary(Json)),
    ok = application:set_env(shikisha, models, #{opencode => [?KIMI]}),
    try
        ok = shikisha_config:take(Config),
        ?assertEqual({ok, []}, application:get_env(shikisha, mcp_servers)),
        ?assertEqual([?KIMI, ?DEEP], shikisha_driver:models(opencode)),
        ?assertEqual(
            [~"mistral-large-4-0", ~"mistral-medium-latest", ~"mistral-small"],
            shikisha_driver:models(vibe)
        ),
        ?assertEqual(
            #{agent => opencode, model => ?DEEP}, maps:get(author, shikisha_config:pair(small))
        ),
        ?assertEqual(
            #{
                author => #{agent => opencode, model => <<>>},
                reviewer => #{agent => vibe, model => <<>>}
            },
            shikisha_config:pair(large)
        ),
        ?assertEqual(#{agent => vibe, model => ~"mistral-small"}, shikisha_config:conductor())
    after
        _ = [
            application:unset_env(shikisha, Key)
         || Key <- [models, model_families, flow_pairs, conductor, mcp_servers]
        ]
    end,
    ?assertEqual(#{agent => vibe, model => <<>>}, shikisha_config:conductor()).

%% The decoded list is stored in `mcp_servers` fail-closed: `take/1` always
%% sets it, even to [], and a config that is gone revokes it.
mcp_storage_test() ->
    _ = application:load(shikisha),
    Server = #{name => ~"kanpan", command => ~"/opt/kanpan", args => [~"mcp"], env => []},
    {ok, Full, []} = shikisha_config:decode(
        iolist_to_binary(
            json:encode(#{~"mcp" => [entry(~"kanpan", ~"/opt/kanpan", [~"mcp"])]})
        )
    ),
    {ok, Empty, []} = shikisha_config:decode(~"{}"),
    try
        ok = shikisha_config:take(Full),
        ?assertEqual({ok, [Server]}, application:get_env(shikisha, mcp_servers)),
        ok = shikisha_config:take(Empty),
        ?assertEqual({ok, []}, application:get_env(shikisha, mcp_servers)),
        ok = shikisha_config:take(Full),
        ok = shikisha_config:load(~"/nonexistent/shikisha/config.json"),
        ?assertEqual({ok, []}, application:get_env(shikisha, mcp_servers))
    after
        _ = [
            application:unset_env(shikisha, Key)
         || Key <- [
                models,
                model_families,
                flow_pairs,
                conductor,
                sandbox,
                orders,
                notify,
                mcp_servers
            ]
        ]
    end.

%% A file that is not there is no settings; one that is not a regular file
%% of at most 64 KB, not JSON, or that others may write changes nothing: it
%% names a command the daemon runs.
load_test() ->
    _ = application:load(shikisha),
    Dir = filename:join(
        filename:basedir(user_cache, "shikisha-tests"),
        integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_path(Dir),
    File = filename:join(Dir, "config.json"),
    try
        ok = shikisha_config:load(File),
        ?assertEqual(undefined, application:get_env(shikisha, flow_pairs)),
        ?assertEqual({ok, []}, application:get_env(shikisha, mcp_servers)),
        ok = file:write_file(File, binary:copy(~" ", 70000)),
        ok = shikisha_config:load(File),
        ?assertEqual(undefined, application:get_env(shikisha, flow_pairs)),
        ?assertEqual({ok, []}, application:get_env(shikisha, mcp_servers)),
        ok = file:write_file(
            File, ~"{\"flows\": {\"large\": {\"author\": \"claude\", \"reviewer\": \"vibe\"}}}"
        ),
        ok = shikisha_config:load(filename:join(Dir, ".")),
        ?assertEqual(undefined, application:get_env(shikisha, flow_pairs)),
        ok = file:change_mode(File, 8#664),
        ok = shikisha_config:load(File),
        ?assertEqual(undefined, application:get_env(shikisha, flow_pairs)),
        ok = file:change_mode(File, 8#644),
        ok = shikisha_config:load(File),
        ?assertMatch(#{author := #{agent := claude}}, shikisha_config:pair(large))
    after
        _ = [
            application:unset_env(shikisha, Key)
         || Key <- [models, model_families, flow_pairs, conductor, mcp_servers]
        ],
        file:del_dir_r(Dir)
    end.

sized_test_() ->
    [
        ?_assertEqual({ok, small}, shikisha_config:sized(~"small")),
        ?_assertEqual({ok, large}, shikisha_config:sized(large)),
        ?_assertEqual(error, shikisha_config:sized(~"Small")),
        ?_assertEqual(error, shikisha_config:sized(plan)),
        ?_assertEqual(error, shikisha_config:sized(3))
    ].

shown_test_() ->
    [
        ?_assertEqual(~"vibe", shikisha_config:shown(#{agent => vibe, model => <<>>})),
        ?_assertEqual(
            ~"opencode:DeepSeek-V4.1-Flash-1214",
            shikisha_config:shown(#{agent => opencode, model => ?DEEP})
        ),
        ?_assertEqual(
            ~"vibe:mistral-large-4-0",
            shikisha_config:shown(#{agent => vibe, model => ~"mistral-large-4-0"})
        )
    ].
