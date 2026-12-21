-module(shikisha_claude_tests).

-include_lib("eunit/include/eunit.hrl").

-define(FLAGS, [
    "-p",
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--verbose",
    "--permission-prompt-tool",
    "stdio"
]).

start() ->
    #{cwd => ~"/work", session_id => undefined, model => ~"", mode => undefined, args => []}.

args_test_() ->
    [
        ?_assertEqual(?FLAGS ++ Expected, shikisha_claude:args(maps:merge(start(), Given)))
     || {Given, Expected} <- [
            {#{}, []},
            {#{model => ~"haiku"}, ["--model", "haiku"]},
            {#{mode => ~"plan"}, ["--permission-mode", "plan"]},
            {#{model => ~"haiku", mode => ~"plan", args => ["--x"]}, [
                "--model", "haiku", "--permission-mode", "plan", "--x"
            ]},
            %% A resumed session has its model already.
            {#{session_id => ~"abc", model => ~"haiku", mode => ~"auto"}, [
                "--resume", "abc", "--permission-mode", "auto"
            ]}
        ]
    ].

%% The set an operator may pick from is the one of the wire format, with
%% nothing that skips permission requests in it.
modes_test() ->
    ?assertEqual(shikisha_proto:modes(), shikisha_claude:modes(claude)),
    ?assertNot(lists:member(~"bypassPermissions", shikisha_claude:modes(claude))),
    ?assertNot(lists:member(~"dontAsk", shikisha_claude:modes(claude))).

%% The driver adds nothing to the wire format and keeps nothing between lines.
wire_test() ->
    {[], State} = shikisha_claude:open(start()),
    Request = #{
        id => ~"r", tool => ~"Bash", input => #{~"command" => ~"ls"}, summary => ~"ls", lines => 0
    },
    ?assertEqual({shikisha_proto:user(~"hi"), State}, shikisha_claude:user(~"hi", State)),
    ?assertEqual({shikisha_proto:allow(Request), State}, shikisha_claude:allow(Request, State)),
    ?assertEqual(
        {shikisha_proto:deny(Request, ~"no"), State}, shikisha_claude:deny(Request, ~"no", State)
    ),
    Line = ~"{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"s\",\"model\":\"m\"}",
    ?assertEqual({[{init, ~"s", ~"m", ~""}], [], State}, shikisha_claude:decode(Line, State)),
    ?assertEqual({[{noise, ~"not json"}], [], State}, shikisha_claude:decode(~"not json", State)),
    ?assertEqual(mixed, shikisha_claude:stderr()),
    ?assertEqual(State, shikisha_claude:code_change(State)).

control_test() ->
    Sent = fun
        ({Out, none}) -> json:decode(iolist_to_binary(Out));
        ({[], Out, none}) -> json:decode(iolist_to_binary(Out))
    end,
    ?assertMatch(
        #{
            ~"type" := ~"control_request",
            ~"request_id" := <<_, _/binary>>,
            ~"request" := #{~"subtype" := ~"interrupt"}
        },
        Sent(shikisha_claude:interrupt(none))
    ),
    ?assertMatch(
        #{~"request" := #{~"subtype" := ~"set_permission_mode", ~"mode" := ~"plan"}},
        Sent(shikisha_claude:mode(~"plan", none))
    ).
