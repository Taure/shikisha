-module(shikisha_proto_tests).

-include_lib("eunit/include/eunit.hrl").

init_test() ->
    Line =
        ~"""
    {"type":"system","subtype":"init","session_id":"abc","model":"claude-haiku-5-5"}
    """,
    ?assertEqual({init, ~"abc", ~"claude-haiku-5-5", ~""}, shikisha_proto:decode(Line)),
    Moded =
        ~"""
    {"type":"system","subtype":"init","session_id":"abc","permissionMode":"auto"}
    """,
    ?assertEqual({init, ~"abc", ~"", ~"auto"}, shikisha_proto:decode(Moded)).

mode_test() ->
    Status =
        ~"""
    {"type":"system","subtype":"status","status":null,"permissionMode":"acceptEdits"}
    """,
    ?assertEqual({mode, ~"acceptEdits"}, shikisha_proto:decode(Status)),
    Answer =
        ~"""
    {"type":"control_response",
     "response":{"subtype":"success","request_id":"7","response":{"mode":"plan"}}}
    """,
    ?assertEqual({mode, ~"plan"}, shikisha_proto:decode(Answer)),
    Other = [
        ~"""
        {"type":"system","subtype":"status","status":"compacting"}
        """,
        ~"""
        {"type":"control_response","response":{"subtype":"success","request_id":"7"}}
        """,
        ~"""
        {"type":"control_response",
         "response":{"subtype":"error","request_id":"7","error":"Cannot set permission mode"}}
        """
    ],
    _ = [?assertEqual(ignore, shikisha_proto:decode(Line)) || Line <- Other],
    ?assertEqual(
        #{
            ~"type" => ~"control_request",
            ~"request_id" => ~"7",
            ~"request" => #{~"subtype" => ~"set_permission_mode", ~"mode" => ~"auto"}
        },
        json:decode(iolist_to_binary(shikisha_proto:mode(~"7", ~"auto")))
    ),
    ?assertEqual([~"default", ~"acceptEdits", ~"auto", ~"plan"], shikisha_proto:modes()).

hook_test() ->
    Line =
        ~"""
    {"type":"system","subtype":"hook_started","session_id":"abc"}
    """,
    ?assertEqual(ignore, shikisha_proto:decode(Line)).

text_test() ->
    Line =
        ~"""
    {"type":"assistant","parent_tool_use_id":null,
     "message":{"content":[{"type":"thinking","thinking":""},{"type":"text","text":"one\ntwo"}]}}
    """,
    ?assertEqual(
        {log, [{said, [{[], ~"one"}]}, {said, [{[], ~"two"}]}]},
        shikisha_proto:decode(Line)
    ).

markdown_test() ->
    Line =
        ~"""
    {"type":"assistant","parent_tool_use_id":null,
     "message":{"content":[{"type":"text","text":"# Plan\n- **do** `it`"}]}}
    """,
    ?assertEqual(
        {log, [
            {said, [{[bold, magenta], ~"Plan"}]},
            {said, [{[cyan], ~"• "}, {[bold], ~"do"}, {[], ~" "}, {[cyan], ~"it"}]}
        ]},
        shikisha_proto:decode(Line)
    ).

subagent_test() ->
    Line =
        ~"""
    {"type":"assistant","parent_tool_use_id":"toolu_1",
     "message":{"content":[{"type":"text","text":"inner"}]}}
    """,
    ?assertEqual(
        {log, [[{[dim], ~"  │ "}, {[], ~"inner"}]]}, shikisha_proto:decode(Line)
    ).

tool_use_test() ->
    Line =
        ~"""
    {"type":"assistant","message":{"content":[
      {"type":"tool_use","name":"Bash","input":{"description":"List","command":"ls\n-la"}},
      {"type":"tool_use","name":"Read","input":{"file_path":"/tmp/a"}},
      {"type":"tool_use","name":"Odd","input":{"n":1}}]}}
    """,
    ?assertEqual(
        {log, [
            [{[tan], ~"▸ "}, {[bold, tan], ~"Bash"}, {[dim], ~"  ls…"}],
            [{[tan], ~"▸ "}, {[bold, tan], ~"Read"}, {[dim], ~"  /tmp/a"}],
            [{[tan], ~"▸ "}, {[bold, tan], ~"Odd"}, {[dim], ~"   {\"n\":1}"}]
        ]},
        shikisha_proto:decode(Line)
    ).

tool_result_test() ->
    Line =
        ~"""
    {"type":"user","message":{"content":[
      {"type":"tool_result","content":"ok\nmore"},
      {"type":"tool_result","is_error":true,"content":[{"type":"text","text":"boom"}]}]}}
    """,
    %% The first line, and what does not fit in it as detail.
    ?assertEqual(
        {log, [
            [{[dim], ~"  ⎿ ok…"}],
            {detail, [{[dim], ~"    ok"}]},
            {detail, [{[dim], ~"    more"}]},
            [{[red], ~"  ⎿ error: boom"}]
        ]},
        shikisha_proto:decode(Line)
    ).

%% What a tool gave back is kept to a number of lines and of bytes, and a
%% character is never cut in two.
gave_test() ->
    ?assertEqual([], shikisha_proto:gave(~"ok\n", [dim])),
    Many = iolist_to_binary([[integer_to_binary(N), ~"\n"] || N <- lists:seq(1, 250)]),
    Gave = shikisha_proto:gave(Many, [dim]),
    ?assertEqual(201, length(Gave)),
    ?assertEqual({detail, [{[dim], ~"    … 50 more lines"}]}, lists:last(Gave)),
    ?assertEqual(
        {detail, [{[dim], ~"    … 1 more line"}]},
        lists:last(
            shikisha_proto:gave(
                iolist_to_binary([[integer_to_binary(N), ~"\n"] || N <- lists:seq(1, 201)]), [dim]
            )
        )
    ),
    Wide = binary:copy(~"é", 3000),
    [{detail, [{[], <<"    ", Cut/binary>>}]}] = shikisha_proto:gave(Wide, []),
    ?assertEqual(<<(binary:copy(~"é", 1000))/binary, "…"/utf8>>, Cut),
    Odd = <<(binary:copy(~"x", 1999))/binary, (binary:copy(~"é", 10))/binary>>,
    [{detail, [{[], <<"    ", Half/binary>>}]}] = shikisha_proto:gave(Odd, []),
    ?assertEqual(<<(binary:copy(~"x", 1999))/binary, "…"/utf8>>, Half).

replayed_user_test() ->
    Line =
        ~"""
    {"type":"user","message":{"content":"plain"}}
    """,
    ?assertEqual(ignore, shikisha_proto:decode(Line)).

%% A text is cut after its two hundredth character, not its two hundredth
%% byte, and one that fits is left as it is.
brief_test_() ->
    Fits = binary:copy(~"å", 200),
    [
        ?_assertEqual(Fits, shikisha_proto:brief(Fits)),
        ?_assertEqual(<<Fits/binary, "…"/utf8>>, shikisha_proto:brief(<<Fits/binary, "x">>)),
        ?_assertEqual(~"a…", shikisha_proto:brief(~"a\nb")),
        ?_assertEqual(~"a", shikisha_proto:brief(~"a\n")),
        ?_assertEqual(~"a", shikisha_proto:brief(~"a\r\n")),
        ?_assertEqual(~"", shikisha_proto:brief(~""))
    ].

long_summary_test() ->
    Command = binary:copy(~"é", 300),
    Line = iolist_to_binary(
        json:encode(#{
            type => assistant,
            message => #{
                content => [#{type => tool_use, name => ~"Bash", input => #{command => Command}}]
            }
        })
    ),
    {log, [[{[tan], ~"▸ "}, {[bold, tan], ~"Bash"}, {[dim], Shown}]]} = shikisha_proto:decode(Line),
    ?assertEqual(string:length(~"  ") + 201, string:length(Shown)),
    ?assertEqual(~"…", string:slice(Shown, string:length(Shown) - 1)).

%% One cluster of many marks is one character, and still cut by its bytes.
marked_summary_test() ->
    Command = <<"a", (binary:copy(<<16#301/utf8>>, 5000))/binary>>,
    Line = iolist_to_binary(
        json:encode(#{
            type => assistant,
            message => #{
                content => [#{type => tool_use, name => ~"Bash", input => #{command => Command}}]
            }
        })
    ),
    {log, [[_, _, {[dim], Shown}]]} = shikisha_proto:decode(Line),
    ?assert(byte_size(Shown) =< 1 + 800 + 3),
    ?assertMatch(<<_/binary>>, unicode:characters_to_binary(Shown)),
    ?assertEqual(~"…", string:slice(Shown, string:length(Shown) - 1)).

more_lines_test() ->
    Line = iolist_to_binary(
        json:encode(#{
            type => control_request,
            request_id => ~"r1",
            request => #{
                subtype => can_use_tool,
                tool_name => ~"Bash",
                input => #{command => ~"echo hi\nrm -rf x"}
            }
        })
    ),
    {permission, #{summary := Summary, lines := Lines}, Detail} = shikisha_proto:decode(Line),
    ?assertEqual(~"echo hi…", Summary),
    ?assertEqual(3, Lines),
    ?assertEqual(
        [
            [{[dim], ~"  │ "}, {[], ~"command:"}],
            [{[dim], ~"  │ "}, {[], ~"  echo hi"}],
            [{[dim], ~"  │ "}, {[], ~"  rm -rf x"}]
        ],
        Detail
    ).

permission(Input) ->
    Line = iolist_to_binary(
        json:encode(#{
            type => control_request,
            request_id => ~"r1",
            request => #{subtype => can_use_tool, tool_name => ~"Edit", input => Input}
        })
    ),
    {permission, #{summary := Summary, lines := Lines}, Detail} = shikisha_proto:decode(Line),
    ?assertEqual(Lines, length(Detail)),
    {Summary, [iolist_to_binary([Text || {_, Text} <- Spans]) || Spans <- Detail]}.

detail_test() ->
    ?assertEqual({~"ls", []}, permission(#{command => ~"ls"})),
    ?assertEqual({~"{\"n\":1}", []}, permission(#{n => 1})),
    ?assertEqual(
        {~"/tmp/a", [
            ~"  │ old_string:",
            ~"  │   a",
            ~"  │   c",
            ~"  │ new_string: b",
            ~"  │ replace_all: true"
        ]},
        permission(#{
            file_path => ~"/tmp/a", old_string => ~"a\nc", new_string => ~"b", replace_all => true
        })
    ),
    Long = binary:copy(~"é", 2500),
    {Cut, [First, Second, Third]} = permission(#{command => Long}),
    ?assertEqual(201, string:length(Cut)),
    ?assertEqual(
        string:length(~"  │ command: ") + 1000 - string:length(~"command: "), string:length(Second)
    ),
    ?assertEqual(Long, iolist_to_binary([strip(Piece) || Piece <- [First, Second, Third]])).

strip(<<"  │ command: "/utf8, Rest/binary>>) -> Rest;
strip(<<"  │ "/utf8, Rest/binary>>) -> Rest.

change_test() ->
    Line = iolist_to_binary(
        json:encode(#{
            type => control_request,
            request_id => ~"r1",
            request => #{
                subtype => can_use_tool,
                tool_name => ~"Edit",
                input => #{file_path => ~"/tmp/a", old_string => ~"a\nc", new_string => ~"b"}
            }
        })
    ),
    {permission, _, Detail} = shikisha_proto:decode(Line),
    ?assertEqual(
        [
            [{[dim], ~"  │ "}, {[], ~"old_string:"}],
            [{[dim], ~"  │ "}, {[red], ~"  a"}],
            [{[dim], ~"  │ "}, {[red], ~"  c"}],
            [{[dim], ~"  │ "}, {[green], ~"new_string: b"}]
        ],
        Detail
    ).

%% Nothing is cut or left out, the field the summary shows included.
full_test() ->
    <<"\n", Content/binary>> = iolist_to_binary([
        [~"\n", integer_to_binary(N)]
     || N <- lists:seq(1, 500)
    ]),
    Wide = binary:copy(~"é", 2500),
    Input = #{
        ~"file_path" => ~"/tmp/a",
        ~"content" => Content,
        ~"old_string" => ~"a\nc",
        ~"new_string" => Wide,
        ~"replace_all" => true
    },
    Lines = shikisha_proto:full(Input),
    ?assertEqual(
        [
            [{[], ~"old_string:"}],
            [{[red], ~"  a"}],
            [{[red], ~"  c"}],
            [{[green], <<"new_string: ", Wide/binary>>}],
            [{[], ~"content:"}],
            [{[green], ~"  1"}]
        ],
        lists:sublist(Lines, 6)
    ),
    ?assertEqual(
        [[{[green], ~"  500"}], [{[], ~"file_path: /tmp/a"}], [{[], ~"replace_all: true"}]],
        lists:nthtail(length(Lines) - 3, Lines)
    ),
    ?assertEqual(507, length(Lines)),
    ?assertEqual([], shikisha_proto:full(#{})),
    ?assertEqual([[{[], ~"n: 1"}]], shikisha_proto:full(#{~"n" => 1, n => 2})).

%% A field of one long line shows its first pieces, copied out of it, and
%% counts the rest without cutting it up.
detail_long_line_test() ->
    Line = iolist_to_binary(
        json:encode(#{
            type => control_request,
            request_id => ~"r1",
            request => #{
                subtype => can_use_tool,
                tool_name => ~"Write",
                input => #{file_path => ~"/tmp/a", content => binary:copy(~"x", 1000 * 1000)}
            }
        })
    ),
    {permission, _, Detail} = shikisha_proto:decode(Line),
    ?assertEqual(201, length(Detail)),
    ?assertEqual([{[bold, red], ~"  │ … 801 more lines not shown"}], lists:last(Detail)),
    Texts = [Text || Spans <- Detail, {_, Text} <- Spans],
    ?assert(lists:max([binary:referenced_byte_size(Text) || Text <- Texts]) < 4096).

%% Past a megabyte, what a tool gave back is cut and says so, and the lines
%% past the ones kept are counted.
gave_big_test() ->
    Big = iolist_to_binary([[binary:copy(~"y", 99), ~"\n"] || _ <- lists:seq(1, 20000)]),
    Gave = shikisha_proto:gave(Big, [dim]),
    ?assertEqual(202, length(Gave)),
    ?assertEqual(
        {detail, [{[dim], <<"    … the rest past 1 MB was not kept"/utf8>>}]}, lists:last(Gave)
    ),
    ?assertEqual({detail, [{[dim], ~"    … 10286 more lines"}]}, lists:nth(201, Gave)).

detail_cap_test() ->
    <<"\n", Content/binary>> = iolist_to_binary([
        [~"\n", integer_to_binary(N)]
     || N <- lists:seq(1, 500)
    ]),
    {~"/tmp/a", Detail} = permission(#{file_path => ~"/tmp/a", content => Content}),
    ?assertEqual(201, length(Detail)),
    ?assertEqual(~"  │ content:", hd(Detail)),
    ?assertEqual(~"  │   199", lists:nth(200, Detail)),
    ?assertEqual(~"  │ … 301 more lines not shown", lists:last(Detail)).

valid_test() ->
    ?assert(shikisha_proto:valid(~"héj")),
    ?assert(shikisha_proto:valid(<<>>)),
    ?assertNot(shikisha_proto:valid(<<"hi", 255>>)),
    ?assertNot(shikisha_proto:valid("hi")),
    ?assertNot(shikisha_proto:valid(2)).

permission_test() ->
    Line =
        ~"""
    {"type":"control_request","request_id":"r1",
     "request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"touch x"}}}
    """,
    Expected = #{
        id => ~"r1",
        tool => ~"Bash",
        input => #{~"command" => ~"touch x"},
        summary => ~"touch x",
        lines => 0
    },
    ?assertEqual({permission, Expected, []}, shikisha_proto:decode(Line)).

cancel_test() ->
    Line =
        ~"""
    {"type":"control_cancel_request","request_id":"r1"}
    """,
    ?assertEqual({cancel, ~"r1"}, shikisha_proto:decode(Line)).

result_test() ->
    Line =
        ~"""
    {"type":"result","subtype":"success","is_error":false,"num_turns":3,
     "total_cost_usd":0.25,"queued_turn_count":1,
     "usage":{"input_tokens":10,"cache_creation_input_tokens":200,
              "cache_read_input_tokens":3000,"output_tokens":45}}
    """,
    ?assertEqual(
        {result, #{
            ok => true, cost => 0.25, turns => 3, queued => 1, reason => ~"success", tokens => 3255
        }},
        shikisha_proto:decode(Line)
    ).

%% What a CLI says it spent is shown and added to. An amount outside any
%% real range is none.
cost_test_() ->
    Spent = fun(Cost) ->
        Line = json:encode(#{type => result, subtype => success, total_cost_usd => Cost}),
        {result, #{cost := Counted}} = shikisha_proto:decode(iolist_to_binary(Line)),
        Counted
    end,
    [
        ?_assertEqual(0.25, shikisha_proto:cost(0.25)),
        ?_assertEqual(3, shikisha_proto:cost(3)),
        ?_assertEqual(0, shikisha_proto:cost(-1)),
        ?_assertEqual(0, shikisha_proto:cost(1.0e9)),
        ?_assertEqual(0, shikisha_proto:cost(1 bsl 2000)),
        ?_assertEqual(0, shikisha_proto:cost(~"1")),
        ?_assertEqual(0.5, Spent(0.5)),
        ?_assertEqual(0, Spent(1 bsl 2000)),
        ?_assertEqual(0, Spent(1.0e300))
    ].

failed_result_test() ->
    Line =
        ~"""
    {"type":"result","subtype":"error_max_turns","is_error":true}
    """,
    ?assertEqual(
        {result, #{
            ok => false,
            cost => 0,
            turns => 0,
            queued => 0,
            reason => ~"error_max_turns",
            tokens => 0
        }},
        shikisha_proto:decode(Line)
    ).

%% A result decodes without a quota flag: only a driver that detects
%% exhaustion adds one, and a rate limit event is not a result.
result_quota_test() ->
    Lines = [
        ~"""
    {"type":"result","subtype":"success","is_error":false}
    """,
        ~"""
    {"type":"result","subtype":"error_max_turns","is_error":true}
    """
    ],
    _ = [
        ?assertNot(maps:is_key(quota, Result))
     || Line <- Lines, {result, Result} <- [shikisha_proto:decode(Line)]
    ],
    ?assertMatch(
        {usage, _},
        shikisha_proto:decode(
            ~"""
        {"type":"rate_limit_event","rate_limit_info":{"rateLimitType":"five_hour","unifiedWindows":{"five_hour":{"utilization":0.9}}}}
        """
        )
    ).

usage_test() ->
    Line =
        ~"""
    {"type":"rate_limit_event","rate_limit_info":{"rateLimitType":"seven_day",
     "unifiedWindows":{"seven_day":{"utilization":0.48},"five_hour":{"utilization":0.9}}}}
    """,
    ?assertEqual(
        {usage, #{window => ~"seven_day", used => 0.48, resets => undefined}},
        shikisha_proto:decode(Line)
    ).

%% When the window starts over, from the window or else from the event.
usage_resets_test() ->
    Line = fun(Info) -> json:encode(#{type => rate_limit_event, rate_limit_info => Info}) end,
    Windows = #{five_hour => #{utilization => 0.9, resetsAt => 1800000000}},
    ?assertEqual(
        {usage, #{window => ~"five_hour", used => 0.9, resets => 1800000000}},
        shikisha_proto:decode(
            iolist_to_binary(Line(#{rateLimitType => five_hour, unifiedWindows => Windows}))
        )
    ),
    Bare = #{five_hour => #{utilization => 0.9}},
    ?assertEqual(
        {usage, #{window => ~"five_hour", used => 0.9, resets => 1700000000}},
        shikisha_proto:decode(
            iolist_to_binary(
                Line(#{rateLimitType => five_hour, unifiedWindows => Bare, resetsAt => 1700000000})
            )
        )
    ),
    _ = [
        ?assertMatch(
            {usage, #{resets := undefined}},
            shikisha_proto:decode(
                iolist_to_binary(
                    Line(#{rateLimitType => five_hour, unifiedWindows => Bare, resetsAt => Bad})
                )
            )
        )
     || Bad <- [-1, 0, ~"soon", 1.5, 1 bsl 41]
    ],
    Long = binary:copy(~"w", 65),
    ?assertEqual(
        ignore,
        shikisha_proto:decode(
            iolist_to_binary(
                Line(#{rateLimitType => Long, unifiedWindows => #{Long => #{utilization => 0.1}}})
            )
        )
    ).

usage_without_window_test() ->
    Line =
        ~"""
    {"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}
    """,
    ?assertEqual(ignore, shikisha_proto:decode(Line)).

noise_test() ->
    ?assertEqual({noise, ~"warning: plain text"}, shikisha_proto:decode(~"warning: plain text")),
    ?assertEqual({noise, ~"42"}, shikisha_proto:decode(~"42")),
    ?assertEqual({noise, ~"caf\x{e9}"}, shikisha_proto:decode(<<"caf", 16#E9>>)).

user_test() ->
    ?assertEqual(
        #{~"type" => ~"user", ~"message" => #{~"role" => ~"user", ~"content" => ~"hi"}},
        wire(shikisha_proto:user(~"hi"))
    ).

allow_test() ->
    Request = #{
        id => ~"r1", tool => ~"Bash", input => #{~"command" => ~"ls"}, summary => ~"ls", lines => 0
    },
    ?assertEqual(
        #{
            ~"type" => ~"control_response",
            ~"response" => #{
                ~"subtype" => ~"success",
                ~"request_id" => ~"r1",
                ~"response" => #{
                    ~"behavior" => ~"allow", ~"updatedInput" => #{~"command" => ~"ls"}
                }
            }
        },
        wire(shikisha_proto:allow(Request))
    ).

deny_test() ->
    Request = #{id => ~"r1", tool => ~"Bash", input => #{}, summary => ~"", lines => 0},
    #{~"response" := #{~"request_id" := ~"r1", ~"response" := Response}} =
        wire(shikisha_proto:deny(Request, ~"no")),
    ?assertEqual(#{~"behavior" => ~"deny", ~"message" => ~"no"}, Response).

interrupt_test() ->
    ?assertEqual(
        #{
            ~"type" => ~"control_request",
            ~"request_id" => ~"7",
            ~"request" => #{~"subtype" => ~"interrupt"}
        },
        wire(shikisha_proto:interrupt(~"7"))
    ).

wire(Encoded) ->
    Line = iolist_to_binary(Encoded),
    ?assertEqual($\n, binary:last(Line)),
    ?assertEqual(1, length(binary:matches(Line, ~"\n"))),
    json:decode(Line).

questions_test() ->
    Input = asking([question(~"Tea or coffee?", [~"Tea", ~"Coffee"])]),
    ?assertEqual(
        [
            #{
                text => ~"Tea or coffee?",
                header => ~"",
                multi => false,
                options => [#{label => ~"Tea", about => ~""}, #{label => ~"Coffee", about => ~""}]
            }
        ],
        shikisha_proto:questions(~"AskUserQuestion", Input)
    ),
    [#{header := ~"Drink", multi := true, options := [#{about := ~"Hot"} | _]}] =
        shikisha_proto:questions(
            ~"AskUserQuestion",
            asking([
                (question(~"Q", [~"Tea"]))#{
                    ~"header" => ~"Drink",
                    ~"multiSelect" => true,
                    ~"options" => [#{~"label" => ~"Tea", ~"description" => ~"Hot"}]
                }
            ])
        ),
    ?assertEqual(none, shikisha_proto:questions(~"Bash", Input)).

questions_refused_test() ->
    None = fun(Input) ->
        ?assertEqual(none, shikisha_proto:questions(~"AskUserQuestion", Input))
    end,
    None(#{}),
    None(asking([])),
    None(asking([question(~"Q", [~"A"]) || _ <- lists:seq(1, 5)])),
    None(asking([question(~"Q", [~"A"]), question(~"Q", [~"B"])])),
    None(asking([question(~"Q", [integer_to_binary(N) || N <- lists:seq(1, 9)])])),
    None(asking([question(~"Q", [])])),
    None(asking([question(<<255>>, [~"A"])])),
    None(asking([question(~"Q", [<<255>>])])),
    None(asking([question(binary:copy(~"q", 2001), [~"A"])])),
    None(asking([#{~"question" => 1, ~"options" => [#{~"label" => ~"A"}]}])),
    None(asking([#{~"question" => ~"Q", ~"options" => [#{~"label" => 7}]}])),
    None(asking([#{~"question" => ~"Q", ~"options" => [nope]}])),
    None(#{~"questions" => nope}).

answered_test() ->
    Input = asking([question(~"A?", [~"x"]), question(~"B?", [~"y"])]),
    Answers = #{~"A?" => ~"x", ~"B?" => ~"my own"},
    ?assertEqual(
        {ok, Input#{~"answers" => Answers}},
        shikisha_proto:answered(~"AskUserQuestion", Input, Answers)
    ),
    Error = fun(Tool, Given) ->
        ?assertEqual(error, shikisha_proto:answered(Tool, Input, Given))
    end,
    Error(~"Bash", Answers),
    Error(~"AskUserQuestion", #{~"A?" => ~"x"}),
    Error(~"AskUserQuestion", Answers#{~"C?" => ~"z"}),
    Error(~"AskUserQuestion", Answers#{~"A?" => ~""}),
    Error(~"AskUserQuestion", Answers#{~"A?" => binary:copy(~"x", 4001)}),
    Error(~"AskUserQuestion", Answers#{~"A?" => <<255>>}),
    Error(~"AskUserQuestion", Answers#{~"A?" => 1}),
    Error(~"AskUserQuestion", [Answers]).

asking(Questions) ->
    #{~"questions" => Questions}.

question(Text, Labels) ->
    #{~"question" => Text, ~"options" => [#{~"label" => Label} || Label <- Labels]}.

%% What a tool was called with starts in one column for short names, and one
%% space after a long one.
called_aligned_test() ->
    Text = fun(Tool) ->
        iolist_to_binary([T || {_, T} <- shikisha_proto:called(Tool, #{~"command" => ~"x"})])
    end,
    ?assertEqual(~"▸ Bash  x", Text(~"Bash")),
    ?assertEqual(~"▸ Write x", Text(~"Write")),
    ?assertEqual(~"▸ WebFetch x", Text(~"WebFetch")).

count_test_() ->
    [
        ?_assertEqual(5, shikisha_proto:count(5)),
        ?_assertEqual(0, shikisha_proto:count(-1)),
        ?_assertEqual(0, shikisha_proto:count(1.5)),
        ?_assertEqual(0, shikisha_proto:count(1 bsl 40)),
        ?_assertEqual(0, shikisha_proto:count(~"5"))
    ].
