-module(shikisha_session_tests).

-include_lib("eunit/include/eunit.hrl").

%% A session from a build before drivers is carried over to the `claude`
%% driver; one that has a driver keeps it, and the driver carries over what
%% it remembered.
code_change_test() ->
    Old = #{id => 1, cwd => ~"/work", pending => []},
    ?assertEqual(
        {ok, working, Old#{driver => shikisha_claude, dstate => none}},
        shikisha_session:code_change(undefined, working, Old, reload)
    ),
    New = Old#{driver => shikisha_claude, dstate => kept},
    ?assertEqual({ok, idle, New}, shikisha_session:code_change(undefined, idle, New, reload)),
    Counting = Old#{driver => shikisha_counting_driver, dstate => 7},
    ?assertEqual(
        {ok, idle, Counting}, shikisha_session:code_change(undefined, idle, Counting, reload)
    ).
