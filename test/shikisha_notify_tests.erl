-module(shikisha_notify_tests).

-include_lib("eunit/include/eunit.hrl").

%% Nothing new is no notification; one thing says what waits and where;
%% several say how many and list the first three. What an agent wrote is
%% never in it, and a directory loses its control characters and anything
%% a notifier could read as markup or an option.
message_test_() ->
    Gate = #{key => {gate, 4}, text => ~"flow 4 at its gate: add <b>x</b>", where => ~"/w/app"},
    Asks = #{
        key => {request, 7}, text => ~"7 asks: bash curl -H 'Authorization: x'", where => ~"/w/b"
    },
    {Title, Body} = shikisha_notify:message([Gate, Asks, Gate, Gate]),
    [
        ?_assertEqual(none, shikisha_notify:message([])),
        ?_assertEqual(
            {~"shikisha: flow 4 is at its gate", ~"/w/app"}, shikisha_notify:message([Gate])
        ),
        ?_assertEqual({~"shikisha: session 7 asks", ~"/w/b"}, shikisha_notify:message([Asks])),
        ?_assertEqual(~"shikisha: 4 things wait on you", Title),
        ?_assertEqual(
            ~"flow 4 is at its gate in /w/app\nsession 7 asks in /w/b\nflow 4 is at its gate in /w/app",
            Body
        ),
        ?_assertEqual(nomatch, binary:match(Body, ~"Authorization")),
        ?_assertEqual(
            {~"shikisha: flow 4 is at its gate", ~"/w/ a href=x y /a     "},
            shikisha_notify:message([Gate#{where := ~"/w/<a href=x>y</a> & \e"}])
        ),
        ?_assertEqual(
            {~"shikisha: flow 4 is at its gate", ~" --app-name=x"},
            shikisha_notify:message([Gate#{where := ~"--app-name=x"}])
        ),
        ?_assertMatch(
            {_, <<"/", _:159/binary>>},
            shikisha_notify:message([Gate#{where := <<"/", (binary:copy(~"a", 500))/binary>>}])
        )
    ].
