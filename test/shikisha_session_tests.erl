-module(shikisha_session_tests).

-include_lib("eunit/include/eunit.hrl").

%% A session from a build before drivers is carried over to the `claude`
%% driver; one that has a driver keeps it and what it remembered.
code_change_test() ->
    Old = #{id => 1, cwd => ~"/work", pending => []},
    ?assertEqual(
        {ok, working, Old#{driver => shikisha_claude, dstate => none}},
        shikisha_session:code_change(undefined, working, Old, reload)
    ),
    New = Old#{driver => shikisha_claude, dstate => kept},
    ?assertEqual({ok, idle, New}, shikisha_session:code_change(undefined, idle, New, reload)).
