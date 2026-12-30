-module(shikisha_cli_tests).

-include_lib("eunit/include/eunit.hrl").

command_test_() ->
    [
        ?_assertEqual({ok, Expected}, shikisha_cli:command(Args, ~"/here"))
     || {Args, Expected} <- [
            {["ls"], ls},
            {["new", "/work/app"], {new, #{cwd => ~"/work/app"}}},
            {["new", "/work/app", " "], {new, #{cwd => ~"/work/app"}}},
            {
                ["new", "/work/app", "review", "#3"],
                {new, #{cwd => ~"/work/app", prompt => ~"review #3"}}
            },
            {["new", "3"], {new, #{cwd => ~"/here/3"}}},
            {["new", "a/b", "go"], {new, #{cwd => ~"/here/a/b", prompt => ~"go"}}},
            {
                ["new", "--mode", "auto", "/w", "go"],
                {new, #{mode => ~"auto", cwd => ~"/w", prompt => ~"go"}}
            },
            {["new", "--agent", "vibe", "/w"], {new, #{agent => vibe, cwd => ~"/w"}}},
            {
                ["new", "--mode", "ask", "--agent", "vibe", "/w", "go"],
                {new, #{agent => vibe, mode => ~"ask", cwd => ~"/w", prompt => ~"go"}}
            },
            {
                ["new", "--agent", "opencode", "--mode", "x", "/w"],
                {new, #{agent => opencode, mode => ~"x", cwd => ~"/w"}}
            },
            {
                ["new", "--agent", "opencode", "--model", "berget/flash", "/w"],
                {new, #{agent => opencode, model => ~"berget/flash", cwd => ~"/w"}}
            },
            {["show", "3"], {show, 3}},
            {["show", "3", "--json"], {show, 3, json}},
            {["send", "3", "hello", "there"], {send, 3, ~"hello there"}},
            {["send", "3", "a  b"], {send, 3, ~"a  b"}},
            {["send", "3", "", "x"], {send, 3, ~" x"}},
            {["send", "12", [26085, 26412]], {send, 12, ~"日本"}},
            {["send", "999999999", "hi"], {send, 999999999, ~"hi"}},
            {["title", "3", "the", "parser"], {title, 3, ~"the parser"}},
            {["wait", "3"], {wait, 3, none}},
            {["wait", "3", "90"], {wait, 3, 90}},
            {["renew", "3"], {renew, 3}},
            {["flow", "approve", "3", "--build"], {flow_approve_build, 3}},
            {["close", "3"], {close, 3}},
            {["fresh", "3"], {fresh, 3}},
            {["allow", "3", "req-1"], {allow, 3, ~"req-1"}},
            {["deny", "3", "req-1"], {deny, 3, ~"req-1"}},
            {["deny", "3", "req-1", "not", "now"], {deny, 3, ~"req-1", ~"not now"}},
            {["flows"], flows},
            {["flow", "plan", "/w", "add", "x"], {flow_plan, #{cwd => ~"/w", task => ~"add x"}}},
            {["flow", "plan", "app", "go"], {flow_plan, #{cwd => ~"/here/app", task => ~"go"}}},
            {
                ["flow", "plan", "--author", "vibe", "--reviewer", "opencode", "/w", "go"],
                {flow_plan, #{author => vibe, reviewer => opencode, cwd => ~"/w", task => ~"go"}}
            },
            {["flow", "plan", "--from", "7"], {flow_plan, #{from => 7}}},
            {
                ["flow", "plan", "--reviewer", "claude", "--from", "7"],
                {flow_plan, #{reviewer => claude, from => 7}}
            },
            {["flow", "build", "/w", "add", "x"], {flow_build, #{cwd => ~"/w", task => ~"add x"}}},
            {["flow", "build", "app", "go"], {flow_build, #{cwd => ~"/here/app", task => ~"go"}}},
            {["flow", "build", "--plan", "3"], {flow_build, #{plan => 3}}},
            {["flow", "task", "app", "go"], {flow_task, #{cwd => ~"/here/app", task => ~"go"}}},
            {
                ["flow", "task", "--size", "small", "--author", "claude", "/w", "go"],
                {flow_task, #{size => small, author => claude, cwd => ~"/w", task => ~"go"}}
            },
            {
                ["flow", "build", "--author", "claude", "--plan", "3"],
                {flow_build, #{author => claude, plan => 3}}
            },
            {["flow", "wait", "2"], {flow_wait, 2, none}},
            {["flow", "wait", "2", "60"], {flow_wait, 2, 60}},
            {["flow", "approve", "2"], {flow_approve, 2}},
            {["flow", "merge", "2"], {flow_merge, 2}},
            {["flow", "hold", "2"], {flow_hold, 2}},
            {["flow", "reject", "2"], {flow_reject, 2, <<>>}},
            {["flow", "reject", "2", "not", "now"], {flow_reject, 2, ~"not now"}},
            {["flow", "back", "2", "more", "tests"], {flow_back, 2, ~"more tests"}},
            {["flow", "size", "2", "small"], {flow_size, 2, small}},
            {["flow", "show", "2", "plan-1.md"], {flow_show, 2, ~"plan-1.md"}},
            {["flow", "show", "2", "-x"], {flow_show, 2, ~"-x"}},
            {["conduct", "/w"], {conduct, #{cwd => ~"/w"}}},
            {["conduct", "/w", " "], {conduct, #{cwd => ~"/w"}}},
            {
                ["conduct", "app", "make", "it", "fast"],
                {conduct, #{cwd => ~"/here/app", task => ~"make it fast"}}
            },
            {
                ["flow", "build", "--size", "large", "/w", "go"],
                {flow_build, #{size => large, cwd => ~"/w", task => ~"go"}}
            },
            {
                [
                    "flow",
                    "build",
                    "--author",
                    "opencode:berget/glm",
                    "--size",
                    "small",
                    "--plan",
                    "3"
                ],
                {flow_build, #{author => ~"opencode:berget/glm", size => small, plan => 3}}
            },
            {
                ["flow", "plan", "--reviewer", "vibe:mistral-large-4-0", "/w", "go"],
                {flow_plan, #{reviewer => ~"vibe:mistral-large-4-0", cwd => ~"/w", task => ~"go"}}
            }
        ]
    ].

usage_test_() ->
    [
        ?_assertEqual(usage, shikisha_cli:command(Args, ~"/here"))
     || Args <- [
            [],
            ["nonsense"],
            ["ls", "-l"],
            ["ls", "3"],
            ["new"],
            ["new", ""],
            ["new", "--mode"],
            ["new", "--mode", "auto"],
            ["new", "--mode", "", "/w"],
            ["new", "--mode", "auto", "--mode", "plan", "/w"],
            ["new", "/w", "--mode", "plan"],
            ["new", "--agent", "gpt", "/w"],
            ["new", "--agent", "vibe", "--agent", "opencode", "/w"],
            ["new", "--agent", "vibe"],
            ["new", "--agent"],
            ["new", "/w", "--agent", "vibe"],
            ["new", "--model"],
            ["new", "--model", "m"],
            ["new", "--model", "", "/w"],
            ["new", "--model", "a", "--model", "b", "/w"],
            ["new", "/w", "--model", "m"],
            ["flow"],
            ["flow", "plan"],
            ["flow", "plan", "/w"],
            ["flow", "plan", "/w", " "],
            ["flow", "plan", "--from"],
            ["flow", "plan", "--from", "x"],
            ["flow", "plan", "--from", "7", "/w"],
            ["flow", "plan", "--author", "gpt", "/w", "go"],
            ["flow", "plan", "--author", "vibe", "--author", "vibe", "/w", "go"],
            ["flow", "plan", "--plan", "3"],
            ["conduct"],
            ["conduct", "--size", "small", "/w"],
            ["flow", "build", "--from", "7"],
            ["flow", "build", "--plan", "x"],
            ["flow", "build", "--plan", "3", "/w"],
            ["flow", "build", "/w"],
            ["flow", "back", "2"],
            ["flow", "size", "2"],
            ["flow", "size", "2", "huge"],
            ["flow", "size", "2", "small", "now"],
            ["flow", "show", "2"],
            ["flow", "show", "2", ""],
            ["flow", "show", "2", "plan-1.md", "now"],
            ["flow", "show", "x", "plan-1.md"],
            ["flow", "build", "--size", "huge", "/w", "go"],
            ["flow", "build", "--size", "small", "--size", "large", "/w", "go"],
            ["flow", "plan", "--size", "small", "/w", "go"],
            ["flow", "plan", "--author", "gpt:x", "/w", "go"],
            ["flow", "plan", "--author", "opencode:--yolo", "/w", "go"],
            ["flow", "approve", "2", "now"],
            ["flow", "wait", "x"],
            ["flow", "nope", "2"],
            ["show"],
            ["show", "3", "req-1"],
            ["show", "3", "--json", "x"],
            ["show", "--json", "3"],
            ["send"],
            ["send", "3"],
            ["send", "3", ""],
            ["send", "3", "", ""],
            ["send", "3", " ", "\t"],
            ["send", "x", "hi"],
            ["send", "3x", "hi"],
            ["send", "0", "hi"],
            ["send", "05", "hi"],
            ["send", "+5", "hi"],
            ["send", "-1", "hi"],
            ["send", "", "hi"],
            ["send", "1000000000", "hi"],
            ["send", "3", [16#D800]],
            ["title"],
            ["wait"],
            ["wait", "3", "0"],
            ["wait", "3", "1234567"],
            ["wait", "3", "x"],
            ["wait", "3", "5", "6"],
            ["renew"],
            ["renew", "3", "now"],
            ["flow", "approve", "3", "--ship"],
            ["flow", "approve", "3", "--build", "now"],
            ["close"],
            ["close", "3", "now"],
            ["close", "x"],
            ["fresh"],
            ["fresh", "3", "now"],
            ["title", "3"],
            ["title", "3", " "],
            ["title", "x", "name"],
            ["allow"],
            ["allow", "3"],
            ["allow", "3", ""],
            ["allow", "3", "req-1", "now"],
            ["allow", "3", lists:duplicate(257, $r)],
            ["deny"],
            ["deny", "3"],
            ["deny", "3", "", "why"],
            ["deny", "3", "req-1", ""],
            ["mode", "3", "bypassPermissions"],
            ["stop", "now"],
            ["daemon", "3"],
            ["flow", "task", "--reviewer", "vibe", "/w", "go"],
            ["flow", "task", "--plan", "3"],
            ["flow", "task", "/w"],
            ["flow", "merge", "2", "now"]
        ]
    ].

%% An argument that is not UTF-8 does not reach the runtime as a string.
not_text_test_() ->
    [
        ?_assertEqual(usage, shikisha_cli:command(Args, ~"/here"))
     || Args <- [
            [{error, [], <<255>>}],
            ["ls", {error, [], <<255>>}],
            ["send", "3", {incomplete, "a", <<195>>}],
            ["send", "3", ~"hi"],
            ["send", "3", [a]],
            ["send", "3", improper($a, $b)],
            ["send", 3, "hi"],
            ls,
            ["ls", $s]
        ]
    ].

improper(Head, Tail) ->
    [Head | Tail].

request_test_() ->
    [
        ?_assertEqual(Request, shikisha_cli:request(Command))
     || {Command, Request} <- [
            {ls, sessions},
            {{new, #{cwd => ~"/w", mode => ~"auto"}}, {start, #{cwd => ~"/w", mode => ~"auto"}}},
            {{show, 3}, sessions},
            {{show, 3, json}, sessions},
            {{send, 3, ~"hi"}, {send, 3, ~"hi"}},
            {{allow, 3, ~"r"}, {allow, 3, ~"r"}},
            {{deny, 3, ~"r"}, {deny, 3, ~"r"}},
            {{deny, 3, ~"r", ~"no"}, {deny, 3, ~"r", ~"no"}},
            {{flow_plan, #{from => 3}}, {flow, #{from => 3}}},
            {{flow_build, #{plan => 3}}, {flow, #{plan => 3, kind => build}}},
            {{flow_task, #{cwd => ~"/w"}}, {flow, #{cwd => ~"/w", kind => task}}},
            {{flow_size, 3, small}, {decide, 3, {size, small}}},
            {{flow_show, 3, ~"plan-1.md"}, {flow_file, 3, ~"plan-1.md"}},
            {{flow_merge, 3}, {decide, 3, merge}},
            {{flow_hold, 3}, {decide, 3, hold}},
            {{conduct, #{cwd => ~"/w"}}, {flow, #{cwd => ~"/w", kind => conduct}}}
        ]
    ].

session() ->
    #{
        id => 7,
        state => awaiting_permission,
        since => 100,
        cwd => ~"/work/app",
        model => ~"fake",
        mode => ~"acceptEdits",
        title => ~"fix the build",
        session_id => ~"s",
        os_pid => 1,
        pending => [
            request(~"r", ~"Bash", #{~"command" => ~"make test"}, ~"make test"),
            request(~"q", ~"Write", #{~"file_path" => ~"/tmp/x"}, ~"/tmp/x")
        ],
        turns => 3,
        cost => 0.126,
        usage => undefined,
        restarts => 0
    }.

request(Id, Tool, Input, Summary) ->
    #{id => Id, tool => Tool, input => Input, summary => Summary, lines => 0}.

printed({ok, Output}) ->
    iolist_to_binary(Output).

ls_test() ->
    Quiet = (session())#{
        id := 8, state := idle, pending := [], mode := ~"", title := ~"", cost := 0
    },
    ?assertEqual(
        [
            ~"7\tawaiting_permission\tacceptEdits\t3\t0.13\t/work/app\tr\tBash make test\tfix the build\tclaude\tfake\t-",
            ~"8\tidle\t-\t3\t0.00\t/work/app\t-\t-\t-\tvibe\tberget/glm\t4",
            ~"9\tidle\t-\t3\t0.00\t/work/app\t-\t-\t-\t-\t-\t-",
            ~""
        ],
        binary:split(
            printed(
                shikisha_cli:reply(ls, [
                    session(),
                    Quiet#{agent => vibe, model := ~"berget/glm", owner => 4},
                    Quiet#{id := 9, agent => ~"e\tvil", model := ~""}
                ])
            ),
            ~"\n",
            [global]
        )
    ),
    ?assertEqual({ok, []}, shikisha_cli:reply(ls, [])).

%% What a session wrote cannot add a field, a line or an escape sequence.
ls_unsafe_test() ->
    Crafted = (session())#{
        title := <<"a\tb\nc\e[2Jd", 16#202E/utf8, "e", 16#2028/utf8, "f">>,
        cwd := <<"/w", 16#9B/utf8, "x">>,
        model := ~"m\tx\ny",
        pending := [request(~"r\t9", ~"Bash\t", #{}, <<"ls\r\n9", 16#2029/utf8, "8">>)]
    },
    ?assertEqual(
        ~"7\tawaiting_permission\tacceptEdits\t3\t0.13\t/w x\tr 9\tBash  ls  9 8\ta b c [2Jd e f\tclaude\tm x y\t-\n",
        printed(shikisha_cli:reply(ls, [Crafted]))
    ),
    ?assertEqual(
        ~"7\tawaiting_permission\tacceptEdits\t3\t0.13\t/work/app\tr\tBash make test\t?\tclaude\tfake\t-\n",
        printed(shikisha_cli:reply(ls, [(session())#{title := <<"a", 255>>}]))
    ).

show_test() ->
    Input = #{~"command" => ~"make test\nrm -rf x", ~"description" => ~"Run the tests"},
    Asking = (session())#{pending := [request(~"r", ~"Bash", Input, ~"make test…")]},
    ?assertEqual(
        ~"r\tBash\ncommand:\n  make test\n  rm -rf x\ndescription: Run the tests\n",
        printed(shikisha_cli:reply({show, 7}, [(session())#{id := 6}, Asking]))
    ),
    %% Only the oldest request is shown: it is the only one that can be answered.
    ?assertEqual(
        ~"r\tBash\ncommand: make test\n", printed(shikisha_cli:reply({show, 7}, [session()]))
    ),
    ?assertEqual(
        {error, ~"no permission request is waiting"},
        shikisha_cli:reply({show, 7}, [(session())#{pending := []}])
    ),
    ?assertEqual({error, ~"that session is gone"}, shikisha_cli:reply({show, 8}, [session()])).

show_unsafe_test() ->
    Input = #{~"command" => <<"ls\e[2J\tx", 16#2028/utf8, "rm -rf /">>},
    Asking = (session())#{pending := [request(~"r\n", ~"Ba\tsh", Input, ~"ls")]},
    ?assertEqual(
        ~"r \tBa sh\ncommand: ls [2J x rm -rf /\n",
        printed(shikisha_cli:reply({show, 7}, [Asking]))
    ).

show_json_test() ->
    Input = #{
        ~"command" => <<"ls\e[2J\tx", 16#2028/utf8, "é 日本 "/utf8, 16#1F600/utf8, 127>>, ~"n" => 3
    },
    Asking = (session())#{pending := [request(~"r\n", ~"Bash", Input, ~"ls")]},
    Line = printed(shikisha_cli:reply({show, 7, json}, [Asking])),
    ?assertEqual([], [C || <<C>> <= Line, C > 16#7e orelse (C < 16#20 andalso C =/= $\n)]),
    ?assertEqual($\n, binary:last(Line)),
    ?assertEqual(
        #{~"request" => ~"r\n", ~"tool" => ~"Bash", ~"input" => Input},
        json:decode(binary:part(Line, 0, byte_size(Line) - 1))
    ),
    ?assertEqual(
        {error, ~"no permission request is waiting"},
        shikisha_cli:reply({show, 7, json}, [(session())#{pending := []}])
    ),
    ?assertEqual(
        {error, ~"that session is gone"}, shikisha_cli:reply({show, 8, json}, [session()])
    ).

reply_test_() ->
    Unknown = {error, ~"the daemon gave an answer this build does not know"},
    [
        ?_assertEqual({ok, []}, shikisha_cli:reply({allow, 7, ~"r"}, ok)),
        ?_assertEqual({ok, []}, shikisha_cli:reply({send, 7, ~"hi"}, ok)),
        ?_assertEqual(
            {error, ~"that session is gone"},
            shikisha_cli:reply({allow, 7, ~"r"}, {error, not_found})
        ),
        ?_assertEqual(
            {error, ~"no permission request is waiting"},
            shikisha_cli:reply({deny, 7, ~"r"}, {error, nothing_pending})
        ),
        ?_assertEqual(
            {error, ~"that is not the request that is waiting now, read it again"},
            shikisha_cli:reply({deny, 7, ~"r", ~"no"}, {error, another_request})
        ),
        ?_assertEqual(
            {error, ~"that session has exited"},
            shikisha_cli:reply({send, 7, ~"hi"}, {error, exited})
        ),
        ?_assertEqual(
            {error, ~"/x [2J is not a directory"},
            shikisha_cli:reply({allow, 7, ~"r"}, {error, {not_a_directory, ~"/x\e[2J"}})
        ),
        ?_assertEqual(
            {error, ~"the daemon went away before it answered"},
            shikisha_cli:reply(ls, {error, disconnected})
        )
        | [
            ?_assertEqual(Unknown, shikisha_cli:reply(Command, Reply))
         || {Command, Reply} <- [
                {{allow, 7, ~"r"}, {ok, 3}},
                {ls, ok},
                {{show, 7}, ok},
                {ls, nonsense},
                {ls, [nonsense]},
                {ls, [#{id => ~"7"}]},
                {ls, improper(session(), nonsense)},
                {ls, [(session())#{cost := 1 bsl 2000}]},
                {ls, [(session())#{cost := -1}]},
                {ls, [(session())#{pending := nonsense}]},
                {ls, [(session())#{pending := [#{id => 3}]}]},
                {{show, 7}, [(session())#{pending := [#{id => ~"r", tool => ~"Bash"}]}]},
                {{show, 7}, [session(), session()]},
                {{send, 7, ~"hi"}, {error, {not_a_directory, 3}}}
            ]
        ]
    ].

%% Without a working directory only an absolute one names where to open.
nowhere_test_() ->
    [
        ?_assertEqual(usage, shikisha_cli:command(["new", "app"], none)),
        ?_assertEqual({ok, {new, #{cwd => ~"/w"}}}, shikisha_cli:command(["new", "/w"], none)),
        ?_assertEqual({ok, ls}, shikisha_cli:command(["ls"], none)),
        ?_assertEqual(usage, shikisha_cli:command(["conduct", "app"], none))
    ].

conduct_reply_test_() ->
    Conduct = {conduct, #{cwd => ~"/w"}},
    [
        ?_assertEqual({ok, [~"4", $\n]}, shikisha_cli:reply(Conduct, {ok, 4})),
        ?_assertEqual(
            {error, ~"the daemon gave an answer this build does not know"},
            shikisha_cli:reply(Conduct, ok)
        )
    ].

new_reply_test_() ->
    New = {new, #{cwd => ~"/w"}},
    [
        ?_assertEqual({ok, [~"12", $\n]}, shikisha_cli:reply(New, {ok, 12})),
        ?_assertEqual(
            {error, ~"/w is not a directory"},
            shikisha_cli:reply(New, {error, {not_a_directory, ~"/w"}})
        ),
        ?_assertEqual(
            {error, ~"the daemon gave an answer this build does not know"},
            shikisha_cli:reply(New, ok)
        )
    ].

flow_show_test() ->
    Command = {flow_show, 7, ~"plan-1.md"},
    ?assertEqual({ok, [~"a plan\n"]}, shikisha_cli:reply(Command, {ok, ~"a plan\n"})),
    ?assertEqual(
        {ok, [~"a plan\n", ~"second\n"]},
        shikisha_cli:reply(Command, {ok, ~"a plan\nsecond"})
    ),
    ?assertEqual(
        {ok, [~"a plan [2J x\n"]},
        shikisha_cli:reply(Command, {ok, <<"a plan\e[2J\tx\n">>})
    ),
    ?assertEqual({error, ~"that flow is gone"}, shikisha_cli:reply(Command, {error, no_flow})),
    ?assertEqual(
        {error, ~"that file is not one the flow has read"},
        shikisha_cli:reply(Command, {error, no_file})
    ),
    {error, ~"the daemon gave an answer this build does not know"} =
        shikisha_cli:reply(Command, ok),
    {error, ~"the daemon gave an answer this build does not know"} =
        shikisha_cli:reply(Command, {ok, "not a binary"}).

approve_build_test() ->
    ?assertEqual({build, 3}, shikisha_cli:request({flow_approve_build, 3})),
    ?assertEqual({ok, [~"5", $\n]}, shikisha_cli:reply({flow_approve_build, 3}, {ok, 5})),
    ?assertMatch({error, _}, shikisha_cli:reply({flow_approve_build, 3}, ok)),
    ?assertEqual(
        {error, ~"only a plan flow is built from its gate"},
        shikisha_cli:reply({flow_approve_build, 3}, {error, not_a_plan})
    ).

wait_test() ->
    ?assertEqual({wait, 3}, shikisha_cli:request({wait, 3, none})),
    ?assertEqual(infinity, shikisha_cli:patience({wait, 3, none})),
    ?assertEqual(90000, shikisha_cli:patience({wait, 3, 90})),
    ?assertEqual(default, shikisha_cli:patience(ls)),
    ?assertEqual({ok, [~"idle", $\n]}, shikisha_cli:reply({wait, 3, none}, {ok, idle})),
    ?assertMatch({error, _}, shikisha_cli:reply({wait, 3, none}, ok)),
    ?assertMatch({error, _}, shikisha_cli:reply({wait, 3, none}, {ok, "idle"})).

%% A line of `flows` ends with the size, the models of the two roles, the
%% tokens, what a standing order does with the flow, and its conductor.
flows_test() ->
    Flow = #{
        id => 4,
        state => at_gate,
        round => 2,
        reason => accepted,
        cwd => ~"/w",
        author => opencode,
        reviewer => vibe,
        sessions => #{author => 9},
        dir => ~"/w/.shikisha/flows/x",
        kind => build,
        branch => ~"flow/x",
        pr => none,
        turns => 3,
        cost => 0.5,
        seconds => 60,
        size => small,
        models => #{author => ~"berget/glm", reviewer => <<>>},
        tokens => 48210
    },
    ?assertEqual(
        {ok, [
            ~"4\tat_gate\t2\taccepted\t/w\topencode:9\tvibe\t/w/.shikisha/flows/x\tbuild\tflow/x\t-\t3\t0.50\t60\tsmall\tberget/glm\t-\t48210\t-\t-\n"
        ]},
        printed_flows(shikisha_cli:reply(flows, [Flow]))
    ),
    ?assertEqual(
        [~"held", ~"by:own", ~"merge:own@1767225600"],
        [
            begin
                {ok, [Line]} = printed_flows(shikisha_cli:reply(flows, [Flow#{order => Order}])),
                lists:nth(19, binary:split(Line, [~"\t", ~"\n"], [global, trim_all]))
            end
         || Order <- [held, {by, ~"own"}, {merging, ~"own", 1767225600}]
        ]
    ),
    {ok, [Child]} = printed_flows(shikisha_cli:reply(flows, [Flow#{parent => 21}])),
    ?assertEqual(~"21", lists:last(binary:split(Child, [~"\t", ~"\n"], [global, trim_all]))),
    ?assertMatch(
        {ok, [<<_/binary>>]},
        printed_flows(shikisha_cli:reply(flows, [maps:without([size, models], Flow)]))
    ),
    ?assertMatch(
        {ok, [
            <<"4\tat_gate\t2\taccepted\t/w\topencode:9\tvibe\t/w/.shikisha/flows/x\tconduct\t",
                _/binary>>
        ]},
        printed_flows(shikisha_cli:reply(flows, [Flow#{kind := conduct}]))
    ).

%% What waits on the operator, as the console's inbox holds it: a request,
%% then a flow at its gate. Session text goes through `safe/1`.
waiting_test() ->
    Status = #{
        sessions => [
            #{
                id => 7,
                state => awaiting_permission,
                since => 1,
                cwd => ~"/w/app",
                pending => [#{id => ~"r1", tool => ~"Bash", summary => ~"ls\e[2J"}]
            },
            #{id => 8, state => working, since => 2, cwd => ~"/w"}
        ],
        flows => [
            #{id => 4, state => at_gate, cwd => ~"/w", kind => plan, round => 1, reason => accepted}
        ]
    },
    ?assertEqual({ok, waiting}, shikisha_cli:command(["waiting"], none)),
    ?assertEqual({ok, {waiting, count}}, shikisha_cli:command(["waiting", "--count"], none)),
    ?assertEqual(status, shikisha_cli:request(waiting)),
    {ok, Lines} = printed_flows(shikisha_cli:reply(waiting, Status)),
    [Asked, Gate] = Lines,
    ?assertMatch(<<"7 asks: Bash ls", _/binary>>, Asked),
    ?assertEqual(nomatch, binary:match(Asked, ~"\e")),
    ?assertEqual(~"flow 4 at its gate: plan, the reviewer accepted it, round 1\t/w\n", Gate),
    ?assertEqual({ok, [~"2", $\n]}, shikisha_cli:reply({waiting, count}, Status)),
    ?assertEqual(
        {ok, [~"0", $\n]},
        shikisha_cli:reply({waiting, count}, Status#{sessions := [], flows := []})
    ).

printed_flows({ok, Lines}) -> {ok, [iolist_to_binary(Line) || Line <- Lines]};
printed_flows(Other) -> Other.
