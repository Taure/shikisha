-module(shikisha_pi_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

-export([ready/1]).

-define(GATE, ~"/run/shikisha/s.pi-gate.ts").

%% pi is started in RPC mode with the gate, and a conversation is taken up
%% again by its id.
args_test() ->
    gate(),
    ?assertEqual(
        ["--mode", "rpc", "-e", "/run/shikisha/s.pi-gate.ts", "--x"],
        shikisha_pi:args((start())#{args := ["--x"]})
    ),
    ?assertEqual(
        ["--mode", "rpc", "-e", "/run/shikisha/s.pi-gate.ts", "--session-id", "abc"],
        shikisha_pi:args((start())#{session_id := ~"abc"})
    ).

%% A box is given to the gate as one argument: the bwrap command, the calls
%% the standing order lets through, and the directory it is for.
box_test() ->
    gate(),
    Box = #{command => ["/usr/bin/bwrap", "--unshare-all"], allow => [~"bash"], cwd => "/w/é"},
    ["--mode", "rpc", "-e", _, "--shikisha-box", Json, "--x"] =
        shikisha_pi:args((start())#{args := ["--x"], box => Box}),
    ?assertEqual(
        #{
            ~"command" => [~"/usr/bin/bwrap", ~"--unshare-all"],
            ~"allow" => [~"bash"],
            ~"cwd" => <<"/w/é"/utf8>>
        },
        json:decode(<<<<C/utf8>> || C <- Json>>)
    ),
    ?assertEqual(
        ["--mode", "rpc", "-e", "/run/shikisha/s.pi-gate.ts"],
        shikisha_pi:args((start())#{box => none})
    ).

%% Without a gate pi is given a path that cannot load, and refuses to start.
no_gate_test() ->
    application:unset_env(shikisha, pi_gate),
    try
        ?assertEqual(undefined, shikisha_pi:gate()),
        ?assertMatch(
            ["--mode", "rpc", "-e", "/nonexistent/" ++ _], shikisha_pi:args(start())
        ),
        ?assertEqual({error, no_gate}, shikisha_pi:install())
    after
        gate()
    end.

gate_beside_socket_test() ->
    application:unset_env(shikisha, pi_gate),
    application:set_env(shikisha, socket, "/run/me/shikisha.sock"),
    try
        ?assertEqual(~"/run/me/shikisha.sock.pi-gate.ts", shikisha_pi:gate())
    after
        application:unset_env(shikisha, socket),
        gate()
    end.

install_test() ->
    Dir = iolist_to_binary(["/tmp/shikisha-pi-", integer_to_list(erlang:unique_integer([positive]))]),
    ok = file:make_dir(Dir),
    Path = <<Dir/binary, "/gate.ts">>,
    application:set_env(shikisha, pi_gate, Path),
    try
        ok = shikisha_pi:install(),
        {ok, Text} = file:read_file(Path),
        ?assertNotEqual(nomatch, binary:match(Text, ~"shikisha-gate")),
        %% A command reaches the box as one argument of `bash -c`, a quote
        %% in it closed and escaped.
        ?assertNotEqual(nomatch, binary:match(Text, <<"replace(/'/g, \"'\\\\''\")">>)),
        %% write and edit run in the box too, the three one at a time, and
        %% the box is dropped when they are not the gate's own.
        ?assertNotEqual(
            nomatch, binary:match(Text, ~"createWriteTool(process.cwd(), { operations: writing })")
        ),
        ?assertNotEqual(
            nomatch, binary:match(Text, ~"createEditTool(process.cwd(), { operations: editing })")
        ),
        ?assertEqual(3, length(binary:matches(Text, ~"executionMode: \"sequential\""))),
        ?assertNotEqual(nomatch, binary:match(Text, ~"tool.sourceInfo?.path === ME")),
        %% pi reads a `file:` URL as the path it names; such a call asks.
        ?assertNotEqual(nomatch, binary:match(Text, ~"/^file:/i.test(path)")),
        ?assertEqual(8#600, mode(Path)),
        ok = file:write_file(Path, ~"export default () => {}"),
        ok = shikisha_pi:install(),
        ?assertEqual({ok, Text}, file:read_file(Path)),
        ?assertEqual({ok, ["gate.ts"]}, file:list_dir(Dir))
    after
        _ = file:del_dir_r(Dir),
        gate()
    end.

mode(Path) ->
    case file:read_file_info(Path) of
        {ok, #file_info{mode = Mode}} when is_integer(Mode) -> Mode band 8#777
    end.

%% What it is in and whether the gate loaded are asked first, and nothing
%% else until both are answered.
open_test() ->
    gate(),
    {Out, State} = shikisha_pi:open(start()),
    ?assertEqual(
        [#{~"id" => ~"1", ~"type" => ~"get_commands"}, #{~"id" => ~"2", ~"type" => ~"get_state"}],
        lines(Out)
    ),
    {Waiting, Asked} = shikisha_pi:user(~"hi", State),
    ?assertEqual(<<>>, iolist_to_binary(Waiting)),
    {Events, Prompt, _} = feed([commands(?GATE), state(~"s-1", 0)], Asked),
    ?assertEqual([{init, ~"s-1", ~"berget/kimi", ~"ask"}], Events),
    ?assertEqual([#{~"id" => ~"3", ~"type" => ~"prompt", ~"message" => ~"hi"}], lines(Prompt)).

%% Answered the other way round, it opens all the same.
open_reversed_test() ->
    gate(),
    {_, State} = shikisha_pi:open(start()),
    {Events, _, _} = feed([state(~"s-1", 0), commands(?GATE)], State),
    ?assertMatch([{init, ~"s-1", _, ~"ask"}], Events).

%% A pi without the gate, or with one from another file, is given no prompt.
ungated_test_() ->
    [
        ?_test(ungated(Commands))
     || Commands <- [
            #{commands => []},
            #{
                commands => [
                    #{
                        name => ~"shikisha-gate",
                        source => extension,
                        sourceInfo => #{path => ~"/tmp/other.ts"}
                    }
                ]
            },
            #{
                commands => [
                    #{name => ~"shikisha-gate", source => prompt, sourceInfo => #{path => ?GATE}}
                ]
            },
            #{}
        ]
    ].

ungated(Data) ->
    gate(),
    {_, State} = shikisha_pi:open(start()),
    {_, Asked} = shikisha_pi:user(~"hi", State),
    {Events, Out, Shut} = feed(
        [
            #{id => ~"1", type => response, command => get_commands, success => true, data => Data},
            state(~"s", 0)
        ],
        Asked
    ),
    ?assertMatch(
        [{result, #{ok := false, turns := 0, reason := <<"the permission gate", _/binary>>}}],
        Events
    ),
    ?assertEqual(<<>>, iolist_to_binary(Out)),
    %% The next prompt asks again from the start.
    {Again, _} = shikisha_pi:user(~"again", Shut),
    ?assertMatch([#{~"type" := ~"get_commands"}, #{~"type" := ~"get_state"}], lines(Again)).

%% A session id pi gives is kept only when it cannot read as a flag.
opaque_test() ->
    gate(),
    {_, State} = shikisha_pi:open(start()),
    {Events, _, _} = feed([commands(?GATE), state(~"--yolo", 0)], State),
    ?assertMatch([{result, #{ok := false}}], Events).

%% pi starts a conversation it no longer has under the same id. That is told.
fresh_test() ->
    gate(),
    {_, State} = shikisha_pi:open((start())#{session_id := ~"s-1"}),
    {Events, _, _} = feed([commands(?GATE), state(~"s-1", 0)], State),
    ?assertMatch([{init, ~"s-1", _, _}, {noise, <<"pi did not have", _/binary>>}], Events),
    {_, Kept} = shikisha_pi:open((start())#{session_id := ~"s-1"}),
    {[{init, _, _, _}], _, _} = feed([commands(?GATE), state(~"s-1", 4)], Kept).

%% The model picked is asked for before the first prompt, which waits.
model_test() ->
    gate(),
    {_, State} = shikisha_pi:open((start())#{model := ~"berget/zai-org/GLM"}),
    {_, Asked} = shikisha_pi:user(~"hi", State),
    {_, Out, Modelling} = feed([commands(?GATE), state(~"s", 0)], Asked),
    ?assertEqual(
        [
            #{
                ~"id" => ~"3",
                ~"type" => ~"set_model",
                ~"provider" => ~"berget",
                ~"modelId" => ~"zai-org/GLM"
            }
        ],
        lines(Out)
    ),
    {Events, Prompt, _} = feed(
        [#{id => ~"3", type => response, command => set_model, success => true}], Modelling
    ),
    ?assertEqual([{model, ~"berget/zai-org/GLM"}], Events),
    ?assertMatch([#{~"type" := ~"prompt", ~"message" := ~"hi"}], lines(Prompt)).

%% A refused model drops the prompts that waited, and the next prompt asks
%% for it again first.
model_refused_test() ->
    gate(),
    {_, State} = shikisha_pi:open((start())#{model := ~"bare"}),
    {_, Asked} = shikisha_pi:user(~"hi", State),
    {_, Out, Modelling} = feed([commands(?GATE), state(~"s", 0)], Asked),
    ?assertMatch([#{~"provider" := ~"", ~"modelId" := ~"bare"}], lines(Out)),
    Refusal = #{
        id => ~"3",
        type => response,
        command => set_model,
        success => false,
        error => ~"Model not found"
    },
    {Events, None, Dropped} = feed([Refusal], Modelling),
    ?assertMatch(
        [
            {result, #{
                ok := false,
                turns := 0,
                reason := <<"pi did not change its model: Model not found">>
            }}
        ],
        Events
    ),
    ?assertEqual(<<>>, iolist_to_binary(None)),
    {Again, _} = shikisha_pi:user(~"again", Dropped),
    ?assertMatch([#{~"type" := ~"set_model"}], lines(Again)).

%% A turn: what pi says when the message is whole, each call and what it
%% gave back, then the end of the run with what it cost.
turn_test() ->
    Busy = busy(),
    {Events, Out, Idle} = feed(
        [
            #{
                type => message_update,
                assistantMessageEvent => #{type => text_delta, delta => ~"run"}
            },
            #{type => message_end, message => assistant([text(~"running it")], 100, 0.25)},
            #{
                type => tool_execution_start,
                toolCallId => ~"c1",
                toolName => bash,
                args => #{command => ~"ls"}
            },
            #{
                type => tool_execution_end,
                toolCallId => ~"c1",
                toolName => bash,
                result => #{content => [text(~"a\nb")]},
                isError => false
            },
            #{type => message_end, message => assistant([text(~"done")], 50, 0.5)},
            #{type => agent_end, messages => []},
            #{type => agent_settled, aborted => false}
        ],
        Busy
    ),
    ?assertMatch(
        [
            {log, [{said, _} | _]},
            {log, [_]},
            {log, [[{[dim], <<"  ⎿ a…"/utf8>>}] | _]},
            {log, [{said, _} | _]},
            {result, #{
                ok := true,
                turns := 1,
                tokens := 150,
                cost := 0.75,
                queued := 0,
                reason := ~"end_turn"
            }}
        ],
        Events
    ),
    ?assertEqual(<<>>, iolist_to_binary(Out)),
    %% Tokens are of the turn, cost of all turns since pi started.
    {_, Next} = shikisha_pi:user(~"more", Idle),
    {More, _, _} = feed(
        [
            #{type => message_end, message => assistant([text(~"ok")], 10, 0.25)},
            #{type => agent_settled}
        ],
        Next
    ),
    ?assertMatch([_, {result, #{tokens := 10, cost := 1.0}}], More).

%% A call that failed is red, and a provider's error is shown.
errors_test() ->
    {Events, _, _} = feed(
        [
            #{
                type => tool_execution_start,
                toolCallId => ~"c1",
                toolName => bash,
                args => #{command => ~"x"}
            },
            #{
                type => message_end,
                message => (assistant([], 0, 0))#{
                    stopReason => error, errorMessage => ~"429 slow down"
                }
            },
            #{
                type => tool_execution_end,
                toolCallId => ~"c1",
                result => #{content => [text(~"no")]},
                isError => true
            }
        ],
        busy()
    ),
    ?assertMatch(
        [
            {log, [_]},
            {noise, ~"429 slow down"},
            {log, [[{[red], <<"  ⎿ bash x: error: no"/utf8>>}] | _]}
        ],
        Events
    ).

%% Quota exhaustion is flagged on the result of the turn that hit it.
quota_test() ->
    Error = ~"HTTP 429 rate_limit_exceeded: weekly quota reset in 95 hours",
    Refused = fun(Text) ->
        feed(
            [
                #{
                    id => ~"3",
                    type => response,
                    command => prompt,
                    success => false,
                    error => Text
                }
            ],
            busy()
        )
    end,
    ?assertMatch({[{result, #{ok := false, quota := true}}], _, _}, Refused(Error)),
    %% Retries exhausted before the refusal say the same thing.
    ?assertMatch(
        {
            [
                {noise, <<"pi tries again: ", _/binary>>},
                {noise, <<"pi gave up: ", _/binary>>},
                {result, #{ok := false, quota := true}}
            ],
            _,
            _
        },
        feed(
            [
                #{type => auto_retry_start, errorMessage => Error},
                #{type => auto_retry_end, success => false, finalError => Error},
                #{
                    id => ~"3",
                    type => response,
                    command => prompt,
                    success => false,
                    error => Error
                }
            ],
            busy()
        )
    ),
    %% The words a provider uses, in the shapes it uses them.
    _ = [
        ?assertMatch({[{result, #{ok := false, quota := true}}], _, _}, Refused(Text))
     || Text <- [
            ~"quota exceeded",
            ~"allowance exhausted",
            ~"budget reached",
            ~"credits depleted",
            ~"out of quota",
            ~"out of credits",
            ~"you have exceeded your quota"
        ]
    ],
    %% A turn whose last message errored keeps the flag until it ends.
    {Said, _, Flagged} = feed(
        [
            #{
                type => message_end,
                message => (assistant([], 0, 0))#{
                    stopReason => error, errorMessage => ~"quota exceeded"
                }
            }
        ],
        busy()
    ),
    ?assertMatch([{noise, ~"quota exceeded"}], Said),
    ?assertMatch(#{quota := true}, Flagged),
    {Ended, _, Next} = feed([#{type => agent_settled, aborted => true}], Flagged),
    ?assertMatch([{result, #{ok := false, quota := true}}], Ended),
    ?assertMatch(#{quota := false}, Next).

%% What only looks like quota exhaustion is not flagged.
quota_not_test() ->
    Refused = fun(Text) ->
        {[{result, Result}], _, _} = feed(
            [
                #{
                    id => ~"3",
                    type => response,
                    command => prompt,
                    success => false,
                    error => Text
                }
            ],
            busy()
        ),
        ?assertNot(maps:is_key(quota, Result))
    end,
    _ = [
        Refused(Text)
     || Text <- [
            ~"401 unauthorized",
            ~"403 forbidden",
            ~"oauth token expired",
            ~"no api key configured",
            ~"token refresh failed",
            ~"request timeout",
            ~"connection refused",
            ~"dns lookup failed",
            ~"The operator did not allow this call.",
            ~"shikisha budget exceeded",
            ~"over budget",
            ~"quota",
            ~"rate limit exceeded",
            ~"internal error"
        ]
    ],
    %% A retry pi recovers from is not exhaustion, whatever it said.
    {_, _, Recovered} = feed(
        [
            #{type => auto_retry_start, errorMessage => ~"HTTP 429 rate_limit_exceeded"},
            #{type => auto_retry_end, success => true}
        ],
        busy()
    ),
    ?assertMatch(#{quota := false}, Recovered),
    %% A tool that failed says nothing about the operator's quota.
    {_, _, Tooled} = feed(
        [
            #{
                type => tool_execution_start,
                toolCallId => ~"c1",
                toolName => bash,
                args => #{command => ~"df"}
            },
            #{
                type => tool_execution_end,
                toolCallId => ~"c1",
                result => #{content => [text(~"Disk quota exceeded")]},
                isError => true
            }
        ],
        busy()
    ),
    ?assertMatch(#{quota := false}, Tooled).

%% A flag does not carry into the next prompt, and a turn that went well
%% never carries one.
quota_reset_test() ->
    {_, _, Flagged} = feed(
        [
            #{
                type => message_end,
                message => (assistant([], 0, 0))#{
                    stopReason => error, errorMessage => ~"quota exceeded"
                }
            }
        ],
        busy()
    ),
    ?assertMatch(#{quota := true}, Flagged),
    {Ended, _, Next} = feed([#{type => agent_settled, aborted => false}], Flagged),
    {result, #{ok := true} = Result} = lists:last(Ended),
    ?assertNot(maps:is_key(quota, Result)),
    ?assertMatch(#{quota := false}, Next),
    {_, Pushed} = shikisha_pi:user(~"more", Next),
    ?assertMatch(#{quota := false}, Pushed),
    {More, _, _} = feed(
        [
            #{type => message_end, message => assistant([text(~"ok")], 10, 0.25)},
            #{type => agent_settled, aborted => false}
        ],
        Pushed
    ),
    {result, #{ok := true} = Last} = lists:last(More),
    ?assertNot(maps:is_key(quota, Last)).

%% The whole error text is matched, not the brief line shown: quota wording
%% past the first 200 bytes or on a later line still flags, and a veto word
%% anywhere in the error vetoes.
quota_whole_text_test() ->
    Padding = binary:copy(~"x", 250),
    Long = <<Padding/binary, " quota exceeded">>,
    Refused = fun(Text) ->
        feed(
            [#{id => ~"3", type => response, command => prompt, success => false, error => Text}],
            busy()
        )
    end,
    _ = [
        ?assertMatch({[{result, #{ok := false, quota := true}}], _, _}, Refused(Text))
     || Text <- [Long, ~"something failed\nquota exceeded"]
    ],
    {[{result, Negative}], _, _} = Refused(
        <<"quota exceeded ", Padding/binary, " but timeout">>
    ),
    ?assertNot(maps:is_key(quota, Negative)),
    ?assertMatch(
        {
            [
                {noise, <<"pi tries again: ", _/binary>>},
                {noise, <<"pi gave up: ", _/binary>>},
                {result, #{ok := false, quota := true}}
            ],
            _,
            _
        },
        feed(
            [
                #{type => auto_retry_start, errorMessage => Long},
                #{type => auto_retry_end, success => false, finalError => Long},
                #{id => ~"3", type => response, command => prompt, success => false, error => Long}
            ],
            busy()
        )
    ),
    {_, _, Flagged} = feed(
        [
            #{
                type => message_end,
                message => (assistant([], 0, 0))#{
                    stopReason => error, errorMessage => ~"something failed\nquota exceeded"
                }
            }
        ],
        busy()
    ),
    ?assertMatch(#{quota := true}, Flagged).

%% A prompt sent while a run is at work waits for its end.
queued_test() ->
    {Out, Busy} = shikisha_pi:user(~"next", busy()),
    ?assertEqual(<<>>, iolist_to_binary(Out)),
    {Events, Prompt, _} = feed([#{type => agent_settled, aborted => false}], Busy),
    ?assertMatch([{result, #{queued := 1}}], Events),
    ?assertMatch([#{~"type" := ~"prompt", ~"message" := ~"next"}], lines(Prompt)).

%% A prompt pi refused ends the turn; one an extension handled is a turn
%% without a run.
prompt_refused_test() ->
    {_, Busy} = shikisha_pi:user(~"go", ready(opened())),
    {Events, _, _} = feed(
        [#{id => ~"3", type => response, command => prompt, success => false, error => ~"busy"}],
        Busy
    ),
    ?assertMatch([{result, #{ok := false, reason := ~"busy"}}], Events),
    {Handled, _, _} = feed(
        [
            #{
                id => ~"3",
                type => response,
                command => prompt,
                success => true,
                data => #{disposition => handled}
            }
        ],
        Busy
    ),
    ?assertMatch([{result, #{ok := true, reason := ~"handled"}}], Handled).

%% The gate's confirm is a request named here; the answer goes back under
%% pi's own id.
permission_test() ->
    {[{permission, #{id := Key, tool := ~"bash", summary := ~"rm x"} = Asking, _}], <<>>, Asked} =
        ask(~"u-1", ~"rm x", busy()),
    ?assertNotEqual(~"u-1", Key),
    {Out, Answered} = shikisha_pi:allow(Asking, Asked),
    ?assertEqual(
        [#{~"type" => ~"extension_ui_response", ~"id" => ~"u-1", ~"confirmed" => true}], lines(Out)
    ),
    ?assertEqual({[], Answered}, shikisha_pi:allow(Asking, Answered)),
    {[{permission, #{id := Other} = Next, _}], <<>>, Again} = ask(~"u-1", ~"rm y", Answered),
    ?assertNotEqual(Key, Other),
    {Denied, _} = shikisha_pi:deny(Next, ~"no", Again),
    ?assertEqual(
        [#{~"type" => ~"extension_ui_response", ~"id" => ~"u-1", ~"confirmed" => false}],
        lines(Denied)
    ).

%% What no operator answers here is cancelled: a dialog of another
%% extension, the gate between prompts, an id that is open twice.
refusals_test() ->
    Cancelled = fun(Id) ->
        [#{~"type" => ~"extension_ui_response", ~"id" => Id, ~"cancelled" => true}]
    end,
    Select = #{
        type => extension_ui_request,
        id => ~"s-1",
        method => select,
        title => ~"Pick",
        options => [~"a"]
    },
    {[{noise, _}], Out, _} = feed([Select], busy()),
    ?assertEqual(Cancelled(~"s-1"), lines(Out)),
    {[{noise, _}], Idle, _} = ask(~"u-1", ~"ls", ready(opened())),
    ?assertEqual(Cancelled(~"u-1"), lines(Idle)),
    Forged = #{
        type => extension_ui_request,
        id => ~"f",
        method => confirm,
        title => ~"shikisha-gate",
        message => ~"not json"
    },
    {[{noise, _}], Bad, _} = feed([Forged], busy()),
    ?assertEqual(Cancelled(~"f"), lines(Bad)),
    {[{permission, #{id := Key} = Asking, _}], _, Asked} = ask(~"u-1", ~"ls", busy()),
    {[{cancel, Key}, {noise, _}], Twice, Shut} = ask(~"u-1", ~"rm x", Asked),
    ?assertEqual(Cancelled(~"u-1"), lines(Twice)),
    ?assertEqual({[], Shut}, shikisha_pi:allow(Asking, Shut)),
    {[], <<>>, _} = feed(
        [#{type => extension_ui_request, id => ~"n", method => setStatus, statusKey => ~"k"}],
        busy()
    ),
    {[{noise, ~"hello"}], <<>>, _} = feed(
        [#{type => extension_ui_request, id => ~"n", method => notify, message => ~"hello"}], busy()
    ).

%% An interrupt cancels what waits, then the run.
interrupt_test() ->
    {[{permission, #{id := Key}, _}], _, Asked} = ask(~"u-1", ~"ls", busy()),
    {Events, Out, Aborting} = shikisha_pi:interrupt(Asked),
    ?assertEqual([{cancel, Key}], Events),
    ?assertMatch(
        [#{~"id" := ~"u-1", ~"cancelled" := true}, #{~"type" := ~"abort"}], lines(Out)
    ),
    {Ended, _, _} = feed([#{type => agent_settled, aborted => true}], Aborting),
    ?assertMatch([{result, #{ok := false, reason := ~"cancelled"}}], Ended),
    {_, Waiting} = shikisha_pi:user(~"hi", opened()),
    ?assertMatch(
        {[{result, #{turns := 0, reason := ~"cancelled"}}], [], _}, shikisha_pi:interrupt(Waiting)
    ),
    ?assertMatch({[], [], _}, shikisha_pi:interrupt(ready(opened()))).

%% A line that is no record is shown as it is.
noise_test() ->
    ?assertMatch({[{noise, ~"oops"}], [], _}, shikisha_pi:decode(~"oops", busy())),
    ?assertMatch({[{noise, _}], [], _}, shikisha_pi:decode(~"[1]", busy())).

mode_test() ->
    State = busy(),
    ?assertEqual({[], State}, shikisha_pi:mode(~"yolo", State)),
    ?assertEqual(State, shikisha_pi:code_change(State)).

%% A session of pi that has said what it is in and has a prompt at work.
busy() ->
    {_, Busy} = shikisha_pi:user(~"go", ready(opened())),
    Busy.

opened() ->
    gate(),
    {_, State} = shikisha_pi:open(start()),
    State.

ready(Opened) ->
    gate(),
    {_, _, Ready} = feed([commands(?GATE), state(~"s", 0)], Opened),
    Ready.

ask(Id, Command, State) ->
    Call = iolist_to_binary(json:encode(#{tool => bash, input => #{command => Command}})),
    feed(
        [
            #{
                type => extension_ui_request,
                id => Id,
                method => confirm,
                title => ~"shikisha-gate",
                message => Call
            }
        ],
        State
    ).

gate() ->
    application:set_env(shikisha, pi_gate, ?GATE).

commands(Path) ->
    #{
        id => ~"1",
        type => response,
        command => get_commands,
        success => true,
        data => #{
            commands => [
                #{name => ~"shikisha-gate", source => extension, sourceInfo => #{path => Path}}
            ]
        }
    }.

state(Session, Count) ->
    #{
        id => ~"2",
        type => response,
        command => get_state,
        success => true,
        data => #{
            sessionId => Session,
            messageCount => Count,
            model => #{provider => ~"berget", id => ~"kimi"}
        }
    }.

assistant(Content, Tokens, Cost) ->
    #{
        role => assistant,
        content => Content,
        usage => #{totalTokens => Tokens, cost => #{total => Cost}}
    }.

text(Text) ->
    #{type => text, text => Text}.

%% The events and lines of the records in turn, and the state after them.
feed(Records, State) ->
    feed(Records, [], [], State).

feed([], Events, Out, State) ->
    {Events, iolist_to_binary(Out), State};
feed([Record | Rest], Events, Out, State) ->
    {More, Written, Next} = shikisha_pi:decode(iolist_to_binary(json:encode(Record)), State),
    feed(Rest, Events ++ More, [Out, Written], Next).

lines(Out) ->
    [json:decode(Line) || Line <- binary:split(iolist_to_binary(Out), ~"\n", [global, trim_all])].

start() ->
    #{cwd => ~"/work", session_id => undefined, model => ~"", mode => undefined, args => []}.

%% The fake pi itself, driven over a port the way the session drives it: its
%% quota prompt comes back as a flagged result.
fake_quota_test_() ->
    [{timeout, 60, fun fake_quota/0}].

fake_quota() ->
    Trapped = process_flag(trap_exit, true),
    Dir = iolist_to_binary([
        "/tmp/fake-pi-quota-", integer_to_list(erlang:unique_integer([positive]))
    ]),
    ok = file:make_dir(Dir),
    Gate = <<Dir/binary, "/gate.ts">>,
    Previous = application:get_env(shikisha, pi_gate),
    application:set_env(shikisha, pi_gate, Gate),
    try
        ok = shikisha_pi:install(),
        Fake = filename:join([
            filename:dirname(code:which(?MODULE)), "shikisha_SUITE_data", "fake_pi"
        ]),
        Port = open_port(
            {spawn_executable, os:find_executable("escript")},
            [{args, [Fake | shikisha_pi:args(start())]}, {line, 65536}, binary, exit_status]
        ),
        try
            {Out, Opened} = shikisha_pi:open(start()),
            true = port_command(Port, Out),
            {Waiting, Queued} = shikisha_pi:user(~"quota", Opened),
            true = port_command(Port, Waiting),
            {Events, _} = pump(Port, [], Queued, []),
            ?assertMatch(
                [
                    {init, _, _, _},
                    {noise, <<"pi tries again: ", _/binary>>},
                    {noise, <<"pi gave up: ", _/binary>>},
                    {result, #{ok := false, quota := true}}
                ],
                Events
            )
        after
            try
                port_close(Port)
            catch
                error:badarg -> true
            end,
            drain(Port)
        end
    after
        case Previous of
            {ok, Value} -> application:set_env(shikisha, pi_gate, Value);
            undefined -> application:unset_env(shikisha, pi_gate)
        end,
        _ = file:del_dir_r(Dir),
        process_flag(trap_exit, Trapped)
    end.

%% The lines the fake writes, decoded as the session decodes them, until the
%% turn's result; each answer goes back to the port as it comes.
pump(Port, Buffer, State, Events) ->
    receive
        {Port, {data, {noeol, Chunk}}} ->
            pump(Port, [Buffer, Chunk], State, Events);
        {Port, {data, {eol, Chunk}}} ->
            {More, Written, Next} = shikisha_pi:decode(iolist_to_binary([Buffer, Chunk]), State),
            true = port_command(Port, Written),
            All = Events ++ More,
            case [Result || Result = {result, _} <- All] of
                [] -> pump(Port, [], Next, All);
                _ -> {All, Next}
            end;
        {Port, {exit_status, Status}} ->
            error({fake_exited, Status, Events});
        {'EXIT', Port, Reason} ->
            error({fake_down, Reason, Events})
    after 20000 ->
        error({fake_timeout, Events})
    end.

%% Consume every message the closed port still owes this process, so the
%% next test running in it sees an empty mailbox.
drain(Port) ->
    receive
        {'EXIT', Port, _} -> drain(Port);
        {Port, _} -> drain(Port)
    after 500 -> true
    end.
