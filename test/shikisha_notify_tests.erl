-module(shikisha_notify_tests).

-include_lib("eunit/include/eunit.hrl").

%% Nothing new is no notification; one thing says what and where; several
%% say how many and list the first three. Session text loses its control
%% characters and is cut.
message_test_() ->
    Gate = #{key => {gate, 4}, text => ~"4 plan at its gate", where => ~"/w/app"},
    Asks = #{key => {request, 7}, text => ~"7 asks: bash rm -rf /tmp/x\e[31m", where => ~"/w/b"},
    {Title, Body} = shikisha_notify:message([Gate, Asks, Gate, Gate]),
    [
        ?_assertEqual(none, shikisha_notify:message([])),
        ?_assertEqual(
            {~"shikisha: waits on you", ~"4 plan at its gate\n/w/app"},
            shikisha_notify:message([Gate])
        ),
        ?_assertEqual(~"shikisha: 4 things wait on you", Title),
        ?_assertEqual(3, length(binary:split(Body, ~"\n", [global]))),
        ?_assertEqual(nomatch, binary:match(Body, ~"\e")),
        ?_assertMatch(
            {_, <<_:160/binary, "\n/w">>},
            shikisha_notify:message([Gate#{text := binary:copy(~"a", 500), where := ~"/w"}])
        )
    ].
