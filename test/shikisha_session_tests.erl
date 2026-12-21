-module(shikisha_session_tests).

-include_lib("eunit/include/eunit.hrl").

%% A session from a build before drivers is carried over to the `claude`
%% driver; one that has a driver keeps it, and the driver carries over what
%% it remembered.
code_change_test() ->
    Old = #{id => 1, cwd => ~"/work", pending => []},
    ?assertEqual(
        {ok, working, Old#{driver => shikisha_claude, dstate => none, first => 0}},
        shikisha_session:code_change(undefined, working, Old, reload)
    ),
    %% A session from before lines had numbers counts from the oldest it keeps.
    Unnumbered = Old#{driver => shikisha_claude, dstate => kept},
    ?assertEqual(
        {ok, idle, Unnumbered#{first => 0}},
        shikisha_session:code_change(undefined, idle, Unnumbered, reload)
    ),
    New = Unnumbered#{first => 12},
    ?assertEqual({ok, idle, New}, shikisha_session:code_change(undefined, idle, New, reload)),
    Counting = Old#{driver => shikisha_counting_driver, dstate => 7, first => 0},
    ?assertEqual(
        {ok, idle, Counting}, shikisha_session:code_change(undefined, idle, Counting, reload)
    ).
