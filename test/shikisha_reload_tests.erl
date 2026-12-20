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
    Holder ! stop.

no_escript_test() ->
    ?assertEqual(undefined, application:get_env(shikisha, escript)),
    ?assertEqual({error, no_escript}, shikisha_reload:run()).

reloaded_test_() ->
    Said = fun(Reply) ->
        {Kind, Message} = shikisha:reloaded(Reply),
        {Kind, iolist_to_binary(Message)}
    end,
    [
        ?_assertEqual(
            {ok, ~"the daemon already runs this build"},
            Said({ok, #{loaded => [], detached => false}})
        ),
        ?_assertEqual(
            {ok, ~"loaded shikisha_fleet shikisha_session, the sessions kept running"},
            Said({ok, #{loaded => [shikisha_fleet, shikisha_session], detached => false}})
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
