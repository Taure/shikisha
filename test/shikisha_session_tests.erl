-module(shikisha_session_tests).

-include_lib("eunit/include/eunit.hrl").

%% A session from a build before drivers is carried over to the `claude`
%% driver; one that has a driver keeps it, and the driver carries over what
%% it remembered.
code_change_test() ->
    Old = #{id => 1, cwd => ~"/work", pending => []},
    ?assertEqual(
        {ok, working, Old#{agent => claude, driver => shikisha_claude, dstate => none, first => 0}},
        shikisha_session:code_change(undefined, working, Old, reload)
    ),
    Driven = Old#{driver => shikisha_claude, dstate => kept, first => 0},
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
    Counting = Old#{agent => vibe, driver => shikisha_counting_driver, dstate => 7, first => 0},
    ?assertEqual(
        {ok, idle, Counting}, shikisha_session:code_change(undefined, idle, Counting, reload)
    ).
