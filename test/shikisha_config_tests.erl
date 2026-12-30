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
        application:unset_env(shikisha, orders)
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
         || Key <- [models, model_families, flow_pairs, conductor]
        ]
    end,
    ?assertEqual(#{agent => vibe, model => <<>>}, shikisha_config:conductor()).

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
        ok = file:write_file(File, binary:copy(~" ", 70000)),
        ok = shikisha_config:load(File),
        ?assertEqual(undefined, application:get_env(shikisha, flow_pairs)),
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
         || Key <- [models, model_families, flow_pairs, conductor]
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
