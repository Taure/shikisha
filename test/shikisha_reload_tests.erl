-module(shikisha_reload_tests).

-include_lib("eunit/include/eunit.hrl").

-define(PROBE, shikisha_probe).

beams_test() ->
    Dir = temp_dir(),
    Probe = probe(Dir, ?PROBE, 1),
    Path = build(Dir, [
        {"shikisha/ebin/shikisha_probe.beam", Probe},
        {"shikisha/ebin/shikisha_other.beam", Probe},
        {"shikisha/ebin/lists.beam", probe(Dir, lists, 1)},
        {"shikisha/ebin/shikisha.app", ~"{application, shikisha, []}."},
        {"shikisha/ebin/shikisha_broken.beam", ~"not a beam"},
        {"other/ebin/shikisha_probe.beam", Probe},
        {"shikisha/priv/shikisha_probe.beam", Probe}
    ]),
    {ok, {?PROBE, Md5}} = beam_lib:md5(Probe),
    ?assertEqual({ok, [{?PROBE, Md5, Probe}]}, shikisha_reload:beams(Path)).

not_a_build_test() ->
    Dir = temp_dir(),
    Text = Dir ++ "/text",
    ok = file:write_file(Text, ~"#!/bin/sh\necho no\n"),
    Source = Dir ++ "/source",
    ok = escript:create(Source, [shebang, {source, ~"main(_) -> ok.\n"}]),
    [
        ?assertEqual({error, {unreadable, Path}}, shikisha_reload:beams(Path))
     || Path <- [Dir ++ "/missing", Dir, Text, Source, "/dev/zero"]
    ],
    ?assertEqual({error, {unreadable, Text}}, shikisha_reload:run(Text)).

%% A build that any user may write to is not read. The group may: with a
%% group per user that is the user.
shared_build_test() ->
    Dir = temp_dir(),
    Path = build(Dir, [{"shikisha/ebin/shikisha_probe.beam", probe(Dir, ?PROBE, 1)}]),
    ok = file:change_mode(Path, 8#775),
    ?assertMatch({ok, [{?PROBE, _, _}]}, shikisha_reload:beams(Path)),
    _ = [
        begin
            ok = file:change_mode(Path, Mode),
            ?assertEqual({error, {shared_build, Path}}, shikisha_reload:beams(Path)),
            ?assertEqual({error, {shared_build, Path}}, shikisha_reload:run(Path))
        end
     || Mode <- [8#666, 8#777, 8#702]
    ].

%% Only what is asked for is unpacked, and only so much of it.
bounded_test_() ->
    {timeout, 60, fun bounded/0}.

bounded() ->
    Dir = temp_dir(),
    Probe = probe(Dir, ?PROBE, 1),
    Wanted = {"shikisha/ebin/shikisha_probe.beam", Probe},
    Zeros = binary:copy(<<0>>, 33 bsl 20),
    ?assertMatch(
        {ok, [{?PROBE, _, _}]},
        shikisha_reload:beams(build(Dir, [Wanted, {"other/big", Zeros}]))
    ),
    Heavy = build(Dir, [Wanted, {"shikisha/ebin/shikisha_big.beam", Zeros}]),
    ?assertEqual({error, {unreadable, Heavy}}, shikisha_reload:beams(Heavy)),
    Many = build(Dir, [
        {"shikisha/ebin/shikisha_" ++ integer_to_list(Count) ++ ".beam", Probe}
     || Count <- lists:seq(1, 257)
    ]),
    ?assertEqual({error, {unreadable, Many}}, shikisha_reload:beams(Many)).

%% The caller gets its answer from a process that does the work, and the lock
%% is free again when it has it.
worker_test() ->
    Path = build(temp_dir(), [{"other/file", ~"nothing to load"}]),
    _ = [?assertEqual({ok, []}, shikisha_reload:run(Path)) || _ <- lists:seq(1, 50)],
    ?assertEqual(undefined, whereis(shikisha_reload)).

reload_test_() ->
    {timeout, 30, fun reload/0}.

reload() ->
    Dir = temp_dir(),
    Module = ?PROBE,
    try
        ?assertEqual({ok, [?PROBE]}, shikisha_reload:run(probed(Dir, 1))),
        ?assertEqual(1, Module:value()),
        ?assertEqual({ok, []}, shikisha_reload:run(probed(Dir, 1))),
        {Holder, Ref} = spawn_monitor(Module, hold, []),
        ?assertEqual({ok, [?PROBE]}, shikisha_reload:run(probed(Dir, 2))),
        ?assertEqual(2, Module:value()),
        %% The holder still runs the first version, so the second has nowhere to go.
        ?assertEqual({error, {busy, [?PROBE]}}, shikisha_reload:run(probed(Dir, 3))),
        ?assertEqual(2, Module:value()),
        ?assert(is_process_alive(Holder)),
        Holder ! stop,
        receive
            {'DOWN', Ref, process, Holder, _} -> ok
        end,
        ?assertEqual({ok, [?PROBE]}, shikisha_reload:run(probed(Dir, 3))),
        ?assertEqual(3, Module:value())
    after
        _ = code:purge(?PROBE),
        _ = code:delete(?PROBE),
        _ = code:purge(?PROBE)
    end.

one_at_a_time_test() ->
    Self = self(),
    Holder = spawn_link(fun() ->
        true = register(shikisha_reload, self()),
        Self ! held,
        receive
            stop -> ok
        end
    end),
    receive
        held -> ok
    end,
    ?assertEqual({error, reloading}, shikisha_reload:run("/nowhere")),
    Ref = monitor(process, Holder),
    Holder ! stop,
    receive
        {'DOWN', Ref, process, Holder, _} -> ok
    end.

no_escript_test() ->
    ?assertEqual(undefined, application:get_env(shikisha, escript)),
    ?assertEqual({error, no_escript}, shikisha_reload:run()).

%% A reload reads the config file again: a configured-invalid pair refuses
%% until the file is corrected, then clears.
config_reload_test() ->
    _ = application:load(shikisha),
    Dir = temp_dir(),
    Path = build(Dir, [{"other/file", ~"nothing to load"}]),
    File = Dir ++ "/config.json",
    OldConfig = os:getenv("SHIKISHA_CONFIG"),
    OldEscript = application:get_env(shikisha, escript),
    try
        ok = file:write_file(
            File,
            ~"{\"flows\": {\"small\": {\"author\": \"vibe\", \"reviewer\": \"vibe\"}}}"
        ),
        true = os:putenv("SHIKISHA_CONFIG", File),
        ok = application:set_env(shikisha, escript, Path),
        ?assertEqual({ok, []}, shikisha_reload:run()),
        ?assertEqual({error, [{pair, same_family}]}, shikisha_config:pair(small)),
        ok = file:write_file(
            File,
            ~"{\"flows\": {\"small\": {\"author\": \"opencode\", \"reviewer\": \"vibe\"}}}"
        ),
        ?assertEqual({ok, []}, shikisha_reload:run()),
        ?assertEqual(
            #{
                author => #{agent => opencode, model => <<>>},
                reviewer => #{agent => vibe, model => <<>>}
            },
            shikisha_config:pair(small)
        )
    after
        case OldConfig of
            false -> os:unsetenv("SHIKISHA_CONFIG");
            ConfigPath -> os:putenv("SHIKISHA_CONFIG", ConfigPath)
        end,
        case OldEscript of
            undefined -> application:unset_env(shikisha, escript);
            {ok, Escript} -> application:set_env(shikisha, escript, Escript)
        end,
        _ = [
            application:unset_env(shikisha, Key)
         || Key <- [
                models,
                model_families,
                flow_pairs,
                flow_invalid,
                conductor,
                sandbox,
                orders,
                notify,
                mcp_servers
            ]
        ]
    end.

%% Older flow Data and old flows files come back with no modes, while a
%% stored mode the role no longer accepts stays an error across reload.
flow_modes_reload_test() ->
    _ = application:load(shikisha),
    Dir = temp_dir(),
    Path = build(Dir, [{"other/file", ~"nothing to load"}]),
    File = Dir ++ "/config.json",
    OldConfig = os:getenv("SHIKISHA_CONFIG"),
    OldEscript = application:get_env(shikisha, escript),
    try
        ok = file:write_file(File, ~"{}"),
        true = os:putenv("SHIKISHA_CONFIG", File),
        ok = application:set_env(shikisha, escript, Path),
        Old = flow_json(#{}),
        ?assertMatch([#{modes := #{}}], decode_flows(Old)),
        Bad = flow_json(#{~"modes" => #{~"reviewer" => ~"smart-approve"}}),
        ?assertEqual([], decode_flows(Bad)),
        ?assertMatch(
            {ok, reviewing, #{modes := #{}}},
            shikisha_flow:code_change(none, reviewing, #{dir => <<>>, spent => #{}}, none)
        ),
        ?assertMatch(
            {ok, reviewing, #{modes := #{reviewer := ~"smart-approve"}}},
            shikisha_flow:code_change(
                none,
                reviewing,
                #{dir => <<>>, spent => #{}, modes => #{reviewer => ~"smart-approve"}},
                none
            )
        ),
        ?assertEqual({ok, []}, shikisha_reload:run()),
        ?assertMatch([#{modes := #{}}], decode_flows(Old)),
        ?assertEqual([], decode_flows(Bad))
    after
        case OldConfig of
            false -> os:unsetenv("SHIKISHA_CONFIG");
            ConfigPath -> os:putenv("SHIKISHA_CONFIG", ConfigPath)
        end,
        case OldEscript of
            undefined -> application:unset_env(shikisha, escript);
            {ok, Escript} -> application:set_env(shikisha, escript, Escript)
        end,
        _ = [
            application:unset_env(shikisha, Key)
         || Key <- [
                models,
                model_families,
                flow_pairs,
                flow_invalid,
                conductor,
                sandbox,
                orders,
                notify,
                mcp_servers
            ]
        ],
        file:del_dir_r(Dir)
    end.

flow_json(Extra) ->
    Base = #{
        ~"id" => 1,
        ~"kind" => ~"build",
        ~"state" => ~"reviewing",
        ~"cwd" => ~"/w",
        ~"dir" => ~"/w/.shikisha/flows/x",
        ~"home" => ~"/s/flows/x",
        ~"task" => ~"add x",
        ~"round" => 2,
        ~"rounds" => 3,
        ~"reason" => ~"none",
        ~"agents" => #{~"author" => ~"opencode", ~"reviewer" => ~"vibe"},
        ~"models" => #{~"author" => ~"", ~"reviewer" => ~""},
        ~"size" => ~"medium",
        ~"sessions" => #{~"author" => 3, ~"reviewer" => 4},
        ~"from" => null,
        ~"step" => null,
        ~"base" => ~"0123abcd",
        ~"shown" => null,
        ~"branch" => ~"flow/20261226-120000-1",
        ~"pr" => null,
        ~"files" => [],
        ~"started" => 1798000000,
        ~"spent" => [],
        ~"held" => null,
        ~"seen" => null,
        ~"proposal" => null,
        ~"children" => [],
        ~"parent" => null
    },
    maps:merge(Base, Extra).

decode_flows(Json) ->
    shikisha_flow_store:decode(
        iolist_to_binary(json:encode(#{~"version" => 1, ~"flows" => [Json]}))
    ).

reloaded_test_() ->
    Said = fun(Reply) ->
        {Kind, Message} = shikisha:reloaded(Reply),
        {Kind, iolist_to_binary(Message)}
    end,
    [
        ?_assertEqual(
            {ok, ~"the daemon already runs this build; it read the config file again"},
            Said({ok, #{loaded => [], detached => false}})
        ),
        ?_assertEqual(
            {ok, ~"loaded shikisha_fleet shikisha_session, the sessions kept running"},
            Said({ok, #{loaded => [shikisha_fleet, shikisha_session], detached => false}})
        ),
        ?_assertEqual(
            {ok, ~"loaded shikisha_fleet from /opt/bin/shi kisha, the sessions kept running"},
            Said(
                {ok, #{
                    loaded => [shikisha_fleet], detached => false, path => "/opt/bin/shi\ekisha"
                }}
            )
        ),
        ?_assertEqual(
            {ok, ~"loaded shikisha_fleet, the sessions kept running"},
            Said({ok, #{loaded => [shikisha_fleet], detached => false, path => undefined}})
        ),
        ?_assertMatch({error, <<"the reload stopped half way", _/binary>>}, Said({error, crashed})),
        ?_assertMatch(
            {error, <<"the build cannot be loaded by this daemon", _/binary>>},
            Said({error, {refused, [{shikisha_fleet, badfile}]}})
        ),
        ?_assertMatch(
            {error, <<"/tmp/x can be written by any user", _/binary>>},
            Said({error, {shared_build, "/tmp/x"}})
        ),
        ?_assertMatch(
            {error, <<"nothing was loaded: a process of [shikisha_session] did not", _/binary>>},
            Said({error, {slow, [shikisha_session]}})
        ),
        ?_assertEqual(
            {error, ~"? is not a build of shikisha"}, Said({error, {unreadable, nonsense}})
        ),
        ?_assertMatch(
            {ok,
                <<"loaded shikisha_conn, the sessions kept running. This build speaks", _/binary>>},
            Said({ok, #{loaded => [shikisha_conn], detached => true}})
        ),
        ?_assertEqual({error, ~"no daemon is running"}, Said({error, no_daemon})),
        ?_assertMatch(
            {error, <<"the running daemon is too old", _/binary>>}, Said({error, unsupported})
        ),
        ?_assertMatch(
            {error, <<"the daemon was not started", _/binary>>}, Said({error, no_escript})
        ),
        ?_assertEqual({error, ~"another reload is running"}, Said({error, reloading})),
        ?_assertEqual(
            {error, ~"/tmp/x is not a build of shikisha"}, Said({error, {unreadable, "/tmp/x"}})
        ),
        ?_assertMatch(
            {error, <<"a process still runs [shikisha_conn] from before", _/binary>>},
            Said({error, {busy, [shikisha_conn]}})
        ),
        ?_assertMatch(
            {error, <<"the new code is loaded, but [shikisha_session] could not", _/binary>>},
            Said({error, {state, [shikisha_session]}})
        ),
        ?_assertEqual(
            {error, ~"the reload failed: {error,disconnected}"}, Said({error, disconnected})
        ),
        ?_assertEqual({error, ~"the reload failed: nonsense"}, Said(nonsense))
    ].

%% No specs, as in the suites: these build values a spec would narrow.
probed(Dir, Value) ->
    build(Dir, [{"shikisha/ebin/shikisha_probe.beam", probe(Dir, ?PROBE, Value)}]).

build(Dir, Files) ->
    Path = filename:join(Dir, "build"),
    ok = escript:create(Path, [shebang, {archive, Files, []}]),
    Path.

probe(Dir, Module, Value) ->
    Source = Dir ++ "/" ++ atom_to_list(Module) ++ ".erl",
    ok = file:write_file(Source, [
        io_lib:format("-module(~s).~n-export([value/0, hold/0]).~n", [Module]),
        io_lib:format("value() -> ~b.~n", [Value]),
        "hold() -> receive stop -> value() end.\n"
    ]),
    {ok, Module, Beam} = compile:file(Source, [binary, no_error_module_mismatch]),
    Beam.

temp_dir() ->
    string:trim(os:cmd("mktemp -d /tmp/shikisha-eunit.XXXXXX")).
