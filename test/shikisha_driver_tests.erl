-module(shikisha_driver_tests).

-include_lib("eunit/include/eunit.hrl").

agents_test() ->
    ?assertEqual([claude], shikisha_driver:agents()),
    ?assertEqual(shikisha_claude, shikisha_driver:module(claude)),
    ?assertEqual(
        lists:usort([shikisha_driver:module(Agent) || Agent <- shikisha_driver:agents()]),
        lists:sort(shikisha_driver:modules())
    ).

%% No driver lets an operator pick a mode that answers every request.
modes_test_() ->
    [
        ?_assertEqual([], [Mode || Mode <- Module:modes(), lists:member(Mode, skipping())])
     || Module <- shikisha_driver:modules()
    ].

%% A request for permission becomes an event and nothing is written back: no
%% driver answers one by itself. A new driver needs a clause in `asking/1`.
never_grants_test_() ->
    [
        fun() ->
            {Line, State} = asking(Module),
            {Events, Out, _} = Module:decode(Line, State),
            ?assertMatch([{permission, #{id := ~"r"}, _}], Events),
            ?assertEqual(<<>>, iolist_to_binary(Out))
        end
     || Module <- shikisha_driver:modules()
    ].

skipping() ->
    [~"bypassPermissions", ~"dontAsk", ~"auto-approve", ~"yolo"].

asking(shikisha_claude) ->
    {_, State} = shikisha_claude:open(start()),
    Line = json:encode(#{
        type => control_request,
        request_id => ~"r",
        request => #{subtype => can_use_tool, tool_name => ~"Bash", input => #{command => ~"ls"}}
    }),
    {iolist_to_binary(Line), State}.

start() ->
    #{cwd => ~"/work", session_id => undefined, model => ~"", mode => undefined, args => []}.
