-module(shikisha_session_tests).

-include_lib("eunit/include/eunit.hrl").

%% A session from a build before drivers is carried over to the `claude`
%% driver; one that has a driver keeps it, and the driver carries over what
%% it remembered.
code_change_test() ->
    Old = #{id => 1, cwd => ~"/work", pending => []},
    Unkept = #{
        history => undefined,
        stored => none,
        saving => false,
        held => false,
        mark => {0, 0},
        seen => true,
        chosen => ~"",
        handoff => none,
        ended => none,
        owner => none,
        conductor => none,
        inputs => none,
        tokens => 0
    },
    ?assertEqual(
        {ok, working,
            maps:merge(
                Old#{agent => claude, driver => shikisha_claude, dstate => none, first => 0}, Unkept
            )},
        shikisha_session:code_change(undefined, working, Old, reload)
    ),
    Driven = maps:merge(Old#{driver => shikisha_claude, dstate => kept, first => 0}, Unkept),
    New = Driven#{agent => claude},
    ?assertEqual({ok, idle, New}, shikisha_session:code_change(undefined, idle, Driven, reload)),
    ?assertEqual({ok, idle, New}, shikisha_session:code_change(undefined, idle, New, reload)),
    %% A session from before lines had numbers counts from the oldest it keeps.
    Unnumbered = maps:remove(first, New),
    ?assertEqual(
        {ok, idle, New}, shikisha_session:code_change(undefined, idle, Unnumbered, reload)
    ),
    Numbered = New#{first => 12},
    ?assertEqual(
        {ok, idle, Numbered}, shikisha_session:code_change(undefined, idle, Numbered, reload)
    ),
    %% A session from before the log was weighed is weighed.
    Logged = New#{log => [[{[], ~"ab"}, {[dim], ~"c"}], {detail, [{[], ~"de"}]}]},
    ?assertEqual(
        {ok, idle, Logged#{bytes => 5, shown => 1}},
        shikisha_session:code_change(undefined, idle, Logged, reload)
    ),
    Counting = maps:merge(
        Old#{agent => vibe, driver => shikisha_counting_driver, dstate => 7, first => 0}, Unkept
    ),
    ?assertEqual(
        {ok, idle, Counting}, shikisha_session:code_change(undefined, idle, Counting, reload)
    ).

%% A session from before its log was kept on disk keeps it from now on, in
%% the file of its id beside the socket of the daemon, and writes it soon.
%% One that exited for good, or that was started with arguments, keeps none.
%% A session from before the window of a limit was kept knows its use alone.
code_change_limit_test() ->
    Old = #{id => 1, cwd => ~"/work", pending => [], usage => 0.4},
    {ok, idle, New} = shikisha_session:code_change(undefined, idle, Old, reload),
    ?assertEqual(#{window => <<>>, used => 0.4, resets => undefined}, maps:get(usage, New)),
    Kept = #{id => 1, cwd => ~"/work", pending => [], usage => undefined},
    {ok, idle, Same} = shikisha_session:code_change(undefined, idle, Kept, reload),
    ?assertEqual(undefined, maps:get(usage, Same)).

code_change_history_test() ->
    Old = #{
        id => 3,
        cwd => ~"/work",
        pending => [],
        agent => claude,
        driver => shikisha_claude,
        dstate => none,
        first => 0,
        args => []
    },
    _ = application:load(shikisha),
    ok = application:set_env(shikisha, socket, ~"/run/sock"),
    try
        {ok, idle, Kept} = shikisha_session:code_change(undefined, idle, Old, reload),
        ?assertMatch(
            #{history := ~"/run/sock.logs/3", stored := none, saving := true}, Kept
        ),
        receive
            save -> ok
        after 5000 -> error(no_save)
        end,
        ?assertMatch(
            {ok, exited, #{history := undefined, saving := false}},
            shikisha_session:code_change(undefined, exited, Old, reload)
        ),
        ?assertMatch(
            {ok, idle, #{history := undefined, saving := false}},
            shikisha_session:code_change(undefined, idle, Old#{args := ["--x"]}, reload)
        )
    after
        application:unset_env(shikisha, socket)
    end.

over_test_() ->
    None = #{usd => none, turns => none},
    [
        ?_assertNot(shikisha_session:over(500, 900, None)),
        ?_assert(shikisha_session:over(3, 0, None#{turns := 3})),
        ?_assertNot(shikisha_session:over(2, 0, None#{turns := 3})),
        ?_assert(shikisha_session:over(0, 10.0, None#{usd := 10})),
        ?_assertNot(shikisha_session:over(0, 9.99, None#{usd := 10})),
        ?_assert(shikisha_session:over(1, 10, #{usd => 10, turns => 3})),
        ?_assert(shikisha_session:over(3, 0.5, #{usd => 10, turns => 3}))
    ].
