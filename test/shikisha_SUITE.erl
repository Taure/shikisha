-module(shikisha_SUITE).

-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1, init_per_testcase/2, end_per_testcase/2]).
-export([
    echo/1,
    markdown/1,
    idle_start/1,
    allow/1,
    questions/1,
    deny/1,
    two_requests/1,
    long_permission/1,
    mode/1,
    mode_resumed/1,
    mode_followed/1,
    interrupt/1,
    resume/1,
    gives_up/1,
    big_line/1,
    noise/1,
    capacity/1,
    low_memory/1,
    bad_directory/1,
    invalid_text/1,
    quiet_crash/1,
    missing_command/1,
    stop_kills/1,
    budget/1,
    read/1,
    fresh/1,
    fresh_given_up/1,
    stop_reaps/1,
    interrupt_drops/1,
    watch/1,
    fleet_restart/1,
    driven/1,
    driven_interrupt/1,
    acp_echo/1,
    acp_allow/1,
    acp_deny/1,
    acp_two/1,
    acp_interrupt/1,
    acp_slow/1,
    acp_refusals/1,
    acp_resume/1,
    acp_load/1,
    acp_locked/1,
    acp_modes/1,
    acp_mode/1,
    acp_mode_kept/1,
    acp_mode_refused/1,
    acp_model/1,
    acp_model_refused/1,
    acp_model_late/1,
    acp_late/1,
    acp_cost/1,
    acp_told/1,
    acp_stderr/1,
    acp_long_line/1,
    acp_deaf/1,
    acp_stop_kills/1,
    pi_echo/1,
    pi_allow/1,
    pi_deny/1,
    pi_interrupt/1,
    pi_resume/1,
    pi_forgets/1,
    pi_ungated/1,
    pi_model/1,
    pi_model_refused/1,
    pi_stop_kills/1,
    invalid_agent/1,
    flow_accept/1,
    flow_fallback_author/1,
    flow_fallback_reviewer/1,
    flow_fallback_conductor/1,
    flow_fallback_build/1,
    notify/1,
    flow_revise/1,
    flow_back/1,
    flow_nudge/1,
    flow_rounds/1,
    flow_slot/1,
    flow_reject/1,
    flow_refused/1,
    flow_from/1,
    flow_build/1,
    flow_task/1,
    flow_land/1,
    flow_ordered/1,
    flow_ship/1,
    flow_plan_fresh/1,
    flow_build_plan/1,
    flow_approve_build/1,
    flow_sizes/1,
    flow_conduct/1,
    flow_conduct_repo/1,
    flow_dropped/1,
    flow_build_refused/1,
    closed_port/1
]).

all() ->
    [
        echo,
        markdown,
        idle_start,
        allow,
        questions,
        deny,
        two_requests,
        long_permission,
        mode,
        mode_resumed,
        mode_followed,
        interrupt,
        resume,
        gives_up,
        big_line,
        noise,
        capacity,
        low_memory,
        bad_directory,
        invalid_text,
        quiet_crash,
        missing_command,
        stop_kills,
        budget,
        read,
        fresh,
        fresh_given_up,
        stop_reaps,
        interrupt_drops,
        watch,
        fleet_restart,
        driven,
        driven_interrupt,
        acp_echo,
        acp_allow,
        acp_deny,
        acp_two,
        acp_interrupt,
        acp_slow,
        acp_refusals,
        acp_resume,
        acp_load,
        acp_locked,
        acp_modes,
        acp_mode,
        acp_mode_kept,
        acp_mode_refused,
        acp_model,
        acp_model_refused,
        acp_model_late,
        acp_late,
        acp_cost,
        acp_told,
        acp_stderr,
        acp_long_line,
        acp_deaf,
        acp_stop_kills,
        pi_echo,
        pi_allow,
        pi_deny,
        pi_interrupt,
        pi_resume,
        pi_forgets,
        pi_ungated,
        pi_model,
        pi_model_refused,
        pi_stop_kills,
        invalid_agent,
        flow_accept,
        flow_fallback_author,
        flow_fallback_reviewer,
        flow_fallback_conductor,
        flow_fallback_build,
        notify,
        flow_revise,
        flow_back,
        flow_nudge,
        flow_rounds,
        flow_slot,
        flow_reject,
        flow_refused,
        flow_from,
        flow_build,
        flow_task,
        flow_land,
        flow_ordered,
        flow_ship,
        flow_plan_fresh,
        flow_build_plan,
        flow_approve_build,
        flow_sizes,
        flow_conduct,
        flow_conduct_repo,
        flow_dropped,
        flow_build_refused,
        closed_port
    ].

init_per_suite(Config) ->
    _ = application:load(shikisha),
    ok = application:set_env(
        shikisha,
        data_dir,
        unicode:characters_to_binary(filename:join(config(priv_dir, Config), "state"))
    ),
    Fake = filename:join(config(data_dir, Config), "fake_claude"),
    ok = application:set_env(shikisha, claude_cmd, ["escript", Fake]),
    %% The same agent twice, each able to take a session up again in the one
    %% way the other is not.
    Acp = filename:join(config(data_dir, Config), "fake_acp"),
    ok = application:set_env(shikisha, opencode_cmd, ["escript", Acp, "--resume"]),
    ok = application:set_env(shikisha, vibe_cmd, ["escript", Acp, "--load"]),
    Pi = filename:join(config(data_dir, Config), "fake_pi"),
    ok = application:set_env(shikisha, pi_cmd, ["escript", Pi]),
    ok = application:set_env(
        shikisha, pi_gate, filename:join(config(priv_dir, Config), "pi-gate.ts")
    ),
    ok = application:set_env(shikisha, min_free_mb, 0),
    Gh = filename:join(config(data_dir, Config), "fake_gh"),
    ok = application:set_env(shikisha, gh_cmd, ["escript", Gh]),
    Answers = filename:join(config(priv_dir, Config), "gh-default"),
    ok = filelib:ensure_path(Answers),
    ok = file:write_file(
        filename:join(Answers, "view.json"), ~"{\"state\":\"OPEN\",\"mergeable\":\"MERGEABLE\"}"
    ),
    true = os:putenv("FAKE_GH_DIR", binary_to_list(bin(Answers))),
    {ok, _} = application:ensure_all_started(shikisha),
    Config.

end_per_suite(_Config) ->
    application:stop(shikisha).

init_per_testcase(_Case, Config) ->
    ok = application:set_env(shikisha, max_sessions, 4),
    Config.

end_per_testcase(_Case, _Config) ->
    ok = application:unset_env(shikisha, budget_turns),
    ok = application:unset_env(shikisha, flow_rounds),
    ok = application:unset_env(shikisha, models),
    ok = application:unset_env(shikisha, flow_pairs),
    ok = application:unset_env(shikisha, flow_fallback),
    ok = application:unset_env(shikisha, conductor),
    ok = application:unset_env(shikisha, flow_land_ms),
    ok = application:unset_env(shikisha, orders),
    ok = application:unset_env(shikisha, order_veto_ms),
    ok = application:unset_env(shikisha, notify),
    _ = [shikisha:stop_session(Id) || #{id := Id} <- shikisha:sessions()],
    until(fun() -> shikisha:sessions() =:= [] end).

echo(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    #{turns := 1, title := ~"hi", session_id := ~"fake-1", model := ~"fake", tokens := 50} =
        state(Id, idle),
    ?assertEqual([~"> hi", ~"echo: hi", ~"✓ done"], log(Id)),
    ok = shikisha:send(Id, ~"again"),
    until(fun() -> maps:get(turns, info(Id)) =:= 2 end),
    #{cost := Cost} = state(Id, idle),
    ?assert(Cost > 0).

markdown(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"**hi** `there`"}),
    _ = state(Id, idle),
    ?assertEqual([~"> **hi** `there`", ~"echo: hi there", ~"✓ done"], log(Id)),
    ?assertEqual(
        [
            [{[bold, cyan], ~"> "}, {[bold], ~"**hi** `there`"}],
            [{[], ~"echo: "}, {[bold], ~"hi"}, {[], ~" "}, {[cyan], ~"there"}],
            [{[green], ~"✓ done"}]
        ],
        shikisha:styled(Id)
    ),
    ?assertEqual({error, not_found}, shikisha:styled(Id + 1)),
    ?assertEqual({error, not_found}, log(Id + 1)).

idle_start(_Config) ->
    {ok, Id} = shikisha:start_session(#{}),
    #{state := idle, title := ~"", turns := 0} = info(Id),
    ?assertEqual({error, nothing_pending}, shikisha:allow(Id, ~"r")),
    ?assertEqual({error, nothing_pending}, shikisha:deny(Id, ~"r")),
    ?assertEqual({error, idle}, shikisha:interrupt(Id)).

allow(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"perm"}),
    #{pending := [#{id := Request, tool := ~"Bash", summary := ~"touch x"}]} =
        state(Id, awaiting_permission),
    ok = shikisha:allow(Id, Request),
    #{pending := []} = state(Id, idle),
    ?assertEqual(
        [
            ~"> perm",
            ~"▸ Bash  touch x",
            ~"? permission: Bash touch x",
            ~"  ⎿ allowed",
            ~"  ⎿ ok",
            ~"allowed",
            ~"✓ done"
        ],
        log(Id)
    ).

%% Questions are allowed with one answer to each of them. Answers that do not
%% fit, and answers to a request that asks nothing, are refused.
questions(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"ask"}),
    #{pending := [#{id := Request, tool := ~"AskUserQuestion"}]} = state(Id, awaiting_permission),
    Tea = ~"Tea or coffee?",
    Days = ~"Which days?",
    Refused = [
        #{Tea => ~"Tea"},
        #{Tea => ~"Tea", Days => ~"Mon", ~"Lunch?" => ~"Yes"},
        #{Tea => ~"", Days => ~"Mon"},
        #{Tea => 1, Days => ~"Mon"},
        #{Tea => <<255>>, Days => ~"Mon"}
    ],
    [?assertEqual({error, not_answers}, shikisha:answers(Id, Request, Bad)) || Bad <- Refused],
    ?assertEqual({error, another_request}, shikisha:answers(Id, ~"req-z", #{Tea => ~"Tea"})),
    ok = shikisha:answers(Id, Request, #{Tea => ~"Tea", Days => ~"Mon, Wed"}),
    _ = state(Id, idle),
    ?assert(lists:member(~"  ⎿ answered", log(Id))),
    ?assert(lists:member(~"answers: Tea or coffee?=Tea; Which days?=Mon, Wed", log(Id))),
    {ok, Other} = shikisha:start_session(#{prompt => ~"perm"}),
    Bash = asked(Other),
    ?assertEqual({error, not_answers}, shikisha:answers(Other, Bash, #{Tea => ~"Tea"})),
    ok = shikisha:allow(Other, Bash).

deny(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"perm"}),
    ok = shikisha:deny(Id, asked(Id), ~"not today"),
    _ = state(Id, idle),
    ?assert(lists:member(~"denied: not today", log(Id))).

%% An answer is for the request it names, and only the oldest can be answered.
two_requests(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"two"}),
    until(fun() -> length(maps:get(pending, info(Id))) =:= 2 end),
    #{pending := [#{id := First}, #{id := Second}], os_pid := OsPid} = info(Id),
    ?assertEqual({error, another_request}, shikisha:allow(Id, Second)),
    ?assertEqual({error, another_request}, shikisha:deny(Id, Second, ~"no")),
    ?assertEqual({error, another_request}, shikisha:allow(Id, ~"req-z")),
    #{state := awaiting_permission, pending := [_, _], os_pid := OsPid} = info(Id),
    ok = shikisha:deny(Id, First, ~"no"),
    ?assertEqual({error, another_request}, shikisha:allow(Id, First)),
    ok = shikisha:allow(Id, Second),
    #{pending := []} = state(Id, idle),
    ?assertEqual({error, nothing_pending}, shikisha:allow(Id, Second)),
    ?assert(lists:member(~"a deny", log(Id))),
    ?assert(lists:member(~"b allow", log(Id))).

long_permission(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"long"}),
    #{pending := [#{summary := ~"echo hi…", lines := 4}]} = state(Id, awaiting_permission),
    ?assertEqual(
        [
            ~"> long",
            ~"? permission: Bash echo hi…",
            ~"  │ command:",
            ~"  │   echo hi",
            ~"  │   rm -rf x",
            ~"  │ description: Say hi"
        ],
        log(Id)
    ),
    ok = shikisha:deny(Id, asked(Id)),
    _ = state(Id, idle).

mode(_Config) ->
    {ok, Id} = shikisha:start_session(#{}),
    #{mode := ~""} = info(Id),
    ok = shikisha:mode(Id, ~"auto"),
    until(fun() -> maps:get(mode, info(Id)) =:= ~"auto" end),
    ?assertEqual([], log(Id)),
    ok = shikisha:mode(Id, ~"plan"),
    until(fun() -> maps:get(mode, info(Id)) =:= ~"plan" end),
    ok = shikisha:send(Id, ~"plan"),
    #{mode := ~"default", state := idle} = state(Id, idle),
    ?assertEqual(
        [~"· mode plan", ~"> plan", ~"· mode default", ~"plan accepted", ~"✓ done"],
        log(Id)
    ),
    _ = [
        ?assertEqual({error, invalid_mode}, switch(Id, Mode))
     || Mode <- [~"bypassPermissions", ~"dontAsk", ~"", auto, <<255>>]
    ],
    ?assertEqual({error, invalid_mode}, shikisha:start_session(#{mode => ~"bypassPermissions"})),
    ?assertEqual({error, invalid_mode}, start(#{mode => auto})),
    ?assertEqual({error, not_found}, shikisha:mode(Id + 1, ~"auto")),
    #{mode := ~"default"} = info(Id).

mode_resumed(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi", mode => ~"acceptEdits"}),
    #{mode := ~"acceptEdits"} = state(Id, idle),
    ok = shikisha:mode(Id, ~"auto"),
    until(fun() -> maps:get(mode, info(Id)) =:= ~"auto" end),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ok = shikisha:send(Id, ~"back"),
    until(fun() -> lists:member(~"echo: back", log(Id)) end),
    #{mode := ~"auto", model := ~"fake-resumed"} = state(Id, idle),
    ?assertEqual(1, length([Line || <<"· mode"/utf8, _/binary>> = Line <- log(Id)])).

mode_followed(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"plan", mode => ~"plan"}),
    #{mode := ~"default"} = state(Id, idle),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ok = shikisha:send(Id, ~"back"),
    until(fun() -> lists:member(~"echo: back", log(Id)) end),
    #{mode := ~"default", model := ~"fake-resumed"} = state(Id, idle).

interrupt(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"slow"}),
    until(fun() -> lists:member(~"thinking", log(Id)) end),
    #{state := working} = info(Id),
    ok = shikisha:interrupt(Id),
    _ = state(Id, idle),
    ?assertEqual(~"✗ error_during_execution", lists:last(log(Id))).

%% What the CLI drops on an interrupt is stopped. What it still holds is not,
%% and neither is the CLI.
interrupt_drops(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"drops"}),
    until(fun() -> [L || <<"child ", _/binary>> = L <- log(Id)] =/= [] end),
    [<<"child ", Pids/binary>>] = [L || <<"child ", _/binary>> = L <- log(Id)],
    [Child, ~"kept", Kept] = binary:split(Pids, ~" ", [global]),
    [Dropped, Held] = [binary_to_integer(Pid) || Pid <- [Child, Kept]],
    #{state := working, os_pid := OsPid} = info(Id),
    ?assert(alive(Dropped)),
    ok = shikisha:interrupt(Id),
    _ = state(Id, idle),
    until(fun() -> not alive(Dropped) end),
    timer:sleep(500),
    ?assert(alive(Held)),
    ?assert(alive(OsPid)),
    ok = shikisha:stop_session(Id),
    until(fun() -> not alive(Held) end).

resume(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    #{os_pid := First} = state(Id, idle),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    #{os_pid := Second, cost := Before} = state(Id, idle),
    ?assertNotEqual(First, Second),
    ok = shikisha:send(Id, ~"back"),
    until(fun() -> lists:member(~"echo: back", log(Id)) end),
    #{model := ~"fake-resumed", restarts := 0, cost := After} = state(Id, idle),
    ?assert(After > Before).

gives_up(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    _ = state(Id, idle),
    _ = [
        begin
            ok = shikisha:send(Id, ~"crash"),
            until(fun() -> maps:get(restarts, info(Id)) =:= Restarts end)
        end
     || Restarts <- [1, 2, 3]
    ],
    ok = shikisha:send(Id, ~"crash"),
    #{os_pid := undefined} = state(Id, exited),
    ?assertEqual({error, exited}, shikisha:send(Id, ~"hi")),
    ?assertEqual(~"! claude exited with status 7", lists:last(log(Id))).

big_line(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"big"}),
    _ = state(Id, idle),
    %% Read whole across the port's line limit, and kept to its first 64 KB.
    [~"> big", Big, ~"✓ done"] = log(Id),
    ?assertEqual(<<(binary:copy(~"x", 65536))/binary, "…"/utf8>>, Big).

noise(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"noise"}),
    _ = state(Id, idle),
    ?assertEqual(
        [~"> noise", ~"! warning: not json", ~"after noise", ~"✓ done"], log(Id)
    ).

capacity(_Config) ->
    ok = application:set_env(shikisha, max_sessions, 2),
    {ok, First} = shikisha:start_session(#{}),
    {ok, _} = shikisha:start_session(#{}),
    ?assertEqual({error, {at_capacity, 2}}, shikisha:start_session(#{})),
    ok = shikisha:stop_session(First),
    until(fun() -> length(shikisha:sessions()) =:= 1 end),
    {ok, _} = shikisha:start_session(#{}).

low_memory(_Config) ->
    ok = application:set_env(shikisha, min_free_mb, 1 bsl 40),
    try
        ?assertMatch({error, {low_memory, _}}, shikisha:start_session(#{}))
    after
        application:set_env(shikisha, min_free_mb, 0)
    end.

bad_directory(_Config) ->
    ?assertEqual(
        {error, {not_a_directory, ~"/no/such/dir"}},
        shikisha:start_session(#{cwd => ~"/no/such/dir"})
    ).

invalid_text(_Config) ->
    ?assertEqual({error, invalid_text}, shikisha:start_session(#{prompt => <<"hi", 255>>})),
    ?assertEqual({error, invalid_text}, shikisha:start_session(#{model => <<255>>})),
    ?assertEqual({error, invalid_text}, start(#{cwd => "/tmp"})),
    ?assertEqual([], shikisha:sessions()),
    {ok, Id} = shikisha:start_session(#{prompt => ~"perm"}),
    #{os_pid := OsPid} = state(Id, awaiting_permission),
    ?assertEqual({error, invalid_text}, shikisha:send(Id, <<255>>)),
    ?assertEqual({error, invalid_text}, shikisha:deny(Id, asked(Id), <<255>>)),
    #{state := awaiting_permission, os_pid := OsPid, pending := [_]} = info(Id),
    ok = shikisha:deny(Id, asked(Id), ~"nej tack"),
    _ = state(Id, idle),
    ?assert(lists:member(~"denied: nej tack", log(Id))).

quiet_crash(Config) ->
    File = filename:join(config(priv_dir, Config), "crash.log"),
    ok = logger:add_handler(quiet_crash, logger_std_h, shikisha_log:file(File)),
    {ok, Id} = shikisha:start_session(#{prompt => ~"word-kumiba"}),
    #{os_pid := OsPid} = state(Id, idle),
    {ok, Pid} = shikisha_fleet:pid(Id),
    _ = sys:replace_state(Pid, fun({State, #{} = Data}) -> {State, maps:remove(log, Data)} end),
    ?assertEqual({error, not_found}, shikisha:send(Id, ~"word-shikii")),
    until(fun() -> shikisha:sessions() =:= [] end),
    until(fun() -> not alive(OsPid) end),
    ok = logger_std_h:filesync(quiet_crash),
    ok = logger:remove_handler(quiet_crash),
    {ok, Logged} = file:read_file(File),
    ct:pal("~ts", [Logged]),
    ?assertNotEqual(nomatch, binary:match(Logged, ~"shikisha_session")),
    ?assertNotEqual(nomatch, binary:match(Logged, ~"gen_statem")),
    ?assertEqual(nomatch, binary:match(Logged, ~"kumiba")),
    ?assertEqual(nomatch, binary:match(Logged, ~"shikii")),
    ?assertEqual(nomatch, binary:match(Logged, ~"fake-1")).

missing_command(_Config) ->
    {ok, Command} = application:get_env(shikisha, claude_cmd),
    ok = application:set_env(shikisha, claude_cmd, ["no-such-claude"]),
    try
        ?assertEqual({error, {not_found, "no-such-claude"}}, shikisha:start_session(#{}))
    after
        application:set_env(shikisha, claude_cmd, Command)
    end.

stop_kills(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"slow"}),
    #{os_pid := OsPid} = state(Id, working),
    ?assert(alive(OsPid)),
    ok = shikisha:stop_session(Id),
    until(fun() -> not alive(OsPid) end),
    ?assertEqual({error, not_found}, info(Id)),
    ?assertEqual({error, not_found}, shikisha:stop_session(Id)).

%% What the CLI started goes with it, and so does one that does not leave
%% when asked.
stop_reaps(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"starts"}),
    #{os_pid := OsPid} = state(Id, working),
    until(fun() -> [L || <<"child ", _/binary>> = L <- log(Id)] =/= [] end),
    [<<"child ", Pid/binary>>] = [L || <<"child ", _/binary>> = L <- log(Id)],
    Child = binary_to_integer(Pid),
    ?assert(alive(Child)),
    ok = shikisha:stop_session(Id),
    until(fun() -> not alive(OsPid) andalso not alive(Child) end).

%% A session that spent its budget at the end of a turn takes no message
%% until it is renewed, and counts from there.
budget(_Config) ->
    {ok, Unbudgeted} = shikisha:start_session(#{}),
    #{budget := none} = info(Unbudgeted),
    ok = shikisha:stop_session(Unbudgeted),
    ok = application:set_env(shikisha, budget_turns, 2),
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    #{turns := 1, held := false} = state(Id, idle),
    ok = shikisha:send(Id, ~"again"),
    until(fun() -> maps:get(held, info(Id)) end),
    #{turns := 2, state := idle, budget := #{turns := {2, 2}, usd := none}} = info(Id),
    ?assertMatch(<<"! budget spent: 2 turns and $0.01", _/binary>>, lists:last(log(Id))),
    ?assertEqual({error, over_budget}, shikisha:send(Id, ~"more")),
    ?assertEqual(ok, shikisha:renew(Id)),
    ?assertEqual({error, not_held}, shikisha:renew(Id)),
    #{held := false, budget := #{turns := {0, 2}}} = info(Id),
    ?assertEqual(~"· budget renewed", lists:last(log(Id))),
    ok = shikisha:send(Id, ~"more"),
    until(fun() -> maps:get(turns, info(Id)) =:= 3 end),
    #{held := false} = state(Id, idle),
    ok = shikisha:send(Id, ~"last"),
    until(fun() -> maps:get(held, info(Id)) end),
    ?assertEqual({error, not_found}, shikisha:renew(Id + 1)),
    %% A session from a build before the budget counts from the reload.
    {ok, Pid} = shikisha_fleet:pid(Id),
    {idle, #{} = Data} = sys:get_state(Pid),
    Old = maps:without([held, mark], Data),
    {ok, idle, New} = shikisha_session:code_change(old, idle, Old, []),
    ?assertMatch(#{held := false, mark := {4, _}}, New).

%% Starting over asks for a handoff, stops the CLI that held the old
%% conversation, and gives the handoff to a new one as its first prompt.
fresh(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    #{os_pid := Old, model := ~"fake"} = state(Id, idle),
    ok = shikisha:send(Id, ~"slow"),
    ?assertEqual({error, busy}, shikisha:fresh(Id)),
    ok = shikisha:interrupt(Id),
    _ = state(Id, idle),
    ?assertEqual(ok, shikisha:fresh(Id)),
    until(fun() -> said(Id, ~"> left: all of it") end),
    #{os_pid := New, model := ~"fake", handoff := false} = state(Id, idle),
    ?assertNotEqual(Old, New),
    ?assertNot(alive(Old)),
    {Before, [Divider | After]} = lists:splitwith(
        fun(Line) when is_binary(Line) -> binary:match(Line, ~"──") =:= nomatch end, log(Id)
    ),
    ?assertMatch(<<"── a new conversation"/utf8, _/binary>>, Divider),
    ?assertMatch([~"> goal: the handoff", ~"> ", ~"> left: all of it" | _], After),
    ?assertMatch([<<"> Write a handoff", _/binary>> | _], [
        Line
     || <<"> Write", _/binary>> = Line <- Before
    ]),
    ?assertEqual({error, not_found}, shikisha:fresh(Id + 1)),
    ok = shikisha:stop_session(Id).

%% While a handoff is written the session takes no message, and one that is
%% interrupted gives the handoff up and goes on as it was.
fresh_given_up(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"slow"}),
    #{os_pid := OsPid} = state(Id, working),
    {ok, Pid} = shikisha_fleet:pid(Id),
    _ = sys:replace_state(Pid, fun({State, #{} = Data}) -> {State, Data#{handoff := []}} end),
    #{handoff := true} = info(Id),
    ?assertEqual({error, handing_over}, shikisha:send(Id, ~"more")),
    ok = shikisha:interrupt(Id),
    #{handoff := false, os_pid := OsPid} = state(Id, idle),
    ?assert(said(Id, ~"! no handoff, the conversation goes on")),
    ok = shikisha:send(Id, ~"more"),
    until(fun() -> said(Id, ~"echo: more") end),
    ok = shikisha:stop_session(Id).

%% A turn that ends is unread until a console reads the log. A script that
%% reads it does not count, and the next turn is unread again.
read(_Config) ->
    {ok, Fresh} = shikisha:start_session(#{}),
    #{state := idle, seen := true} = info(Fresh),
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    #{seen := false} = state(Id, idle),
    _ = log(Id),
    #{seen := false} = info(Id),
    _ = shikisha:styled(Id, 0),
    #{seen := true} = info(Id),
    ok = shikisha:send(Id, ~"slow"),
    #{seen := true} = state(Id, working),
    ok = shikisha:interrupt(Id),
    #{seen := false} = state(Id, idle).

watch(_Config) ->
    ok = shikisha:watch(),
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    receive
        {shikisha, Id, changed} -> ok
    after 5000 -> ct:fail(no_change)
    end,
    _ = state(Id, idle),
    ok = shikisha:stop_session(Id),
    gone(Id).

fleet_restart(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    _ = state(Id, idle),
    [Old] = [Pid || Pid <- [whereis(shikisha_fleet)], is_pid(Pid)],
    exit(Old, kill),
    until(fun() -> is_pid(whereis(shikisha_fleet)) andalso whereis(shikisha_fleet) =/= Old end),
    #{state := idle} = info(Id),
    {ok, Next} = shikisha:start_session(#{}),
    ?assert(Next > Id).

%% What a driver answers to a line is all used: its events in their order,
%% the lines it wants written, and the state it is handed with the next line.
driven(_Config) ->
    {ok, Id} = shikisha:start_session(#{}),
    Pid = counting(Id),
    ok = shikisha:send(Id, ~"hi"),
    until(fun() -> lists:member(~"echo: from the driver", log(Id)) end),
    _ = state(Id, idle),
    ?assertEqual(
        [~"> hi", ~"echo: hi", ~"the driver read a result", ~"✓ done"],
        lists:sublist(log(Id), 4)
    ),
    {_, #{dstate := Count}} = sys:get_state(Pid),
    ?assert(Count > 101).

%% An interrupt can settle a request by itself, and the session then no
%% longer holds it for an answer.
driven_interrupt(_Config) ->
    {ok, Id} = shikisha:start_session(#{}),
    _ = counting(Id),
    ok = shikisha:send(Id, ~"two"),
    _ = state(Id, awaiting_permission),
    until(fun() -> [Request || #{id := Request} <- pending(Id)] =:= [~"req-a", ~"req-b"] end),
    ok = shikisha:interrupt(Id),
    until(fun() -> not lists:member(~"req-a", [Request || #{id := Request} <- pending(Id)]) end),
    ?assertEqual({error, another_request}, shikisha:allow(Id, ~"req-a")).

%% An agent that speaks the Agent Client Protocol is a session like any
%% other: a handshake nobody sees, then prompts and turns. It shows the
%% model the agent says it is on.
acp_echo(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"hi"}),
    #{
        agent := opencode,
        session_id := <<"acp-", _/binary>>,
        model := ~"fake-default",
        mode := ~"accept-edits"
    } =
        First = state(Id, idle),
    ?assertMatch(#{turns := 1, cost := 0.01, title := ~"hi"}, First),
    ?assertEqual([~"> hi", ~"echo: hi", ~"✓ done"], log(Id)),
    ok = shikisha:send(Id, ~"first"),
    ok = shikisha:send(Id, ~"second"),
    until(fun() -> maps:get(turns, info(Id)) =:= 3 end),
    #{cost := Cost} = state(Id, idle),
    ?assert(Cost > 0.029 andalso Cost < 0.031),
    ?assertEqual(
        [~"> first", ~"> second", ~"echo: first", ~"✓ done", ~"echo: second", ~"✓ done"],
        lists:nthtail(3, log(Id))
    ),
    ok = shikisha:send(Id, ~"big"),
    until(fun() -> maps:get(turns, info(Id)) =:= 4 end),
    ?assert(lists:any(fun(Line) when is_binary(Line) -> byte_size(Line) > 1000 end, log(Id))),
    {ok, Quota} = shikisha:start_session(#{agent => vibe, prompt => ~"quota"}),
    #{ended := quota} = state(Quota, idle),
    ?assertEqual(#{quota => true}, maps:with([quota], entry(Quota))),
    ok = shikisha:send(Quota, ~"limited"),
    #{ended := ran} = state(Quota, idle),
    ?assertEqual(#{}, maps:with([quota], entry(Quota))).

acp_allow(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"perm"}),
    #{pending := [#{id := Request, tool := ~"bash", summary := ~"touch x"}]} =
        state(Id, awaiting_permission),
    ?assert(lists:member(~"? permission: bash touch x", log(Id))),
    %% The name of a request is not the id the agent gave it.
    ?assertEqual({error, another_request}, shikisha:allow(Id, ~"p-1")),
    ok = shikisha:allow(Id, Request),
    _ = state(Id, idle),
    ?assert(lists:member(~"\"p-1\" once", log(Id))),
    ?assertNot(lists:member(~"\"p-1\" always", log(Id))).

%% The agent is refused. The protocol has no place for the reason.
acp_deny(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => vibe, prompt => ~"perm"}),
    ok = shikisha:deny(Id, asked(Id), ~"not today"),
    _ = state(Id, idle),
    ?assert(lists:member(~"\"p-1\" no", log(Id))),
    ?assertNot(said(Id, ~"not today")).

acp_two(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"two"}),
    %% The agent asks twice; the session awaits permission from the first.
    until(fun() -> length(maps:get(pending, info(Id), [])) =:= 2 end),
    #{pending := [#{id := One, summary := ~"ls"}, #{id := Two, summary := ~"rm -rf x"}]} =
        state(Id, awaiting_permission),
    ?assertEqual({error, another_request}, shikisha:allow(Id, Two)),
    ok = shikisha:deny(Id, One),
    #{pending := [#{id := Two}]} = state(Id, awaiting_permission),
    ok = shikisha:allow(Id, Two),
    _ = state(Id, idle),
    ?assert(lists:member(~"7 no", log(Id))),
    ?assert(lists:member(~"8 once", log(Id))).

%% An interrupt closes the request that waits: the agent is told it is
%% cancelled, and nobody can allow it after that.
acp_interrupt(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"perm"}),
    Request = asked(Id),
    ok = shikisha:interrupt(Id),
    #{pending := []} = state(Id, idle),
    ?assert(lists:member(~"\"p-1\" cancelled", log(Id))),
    ?assertEqual(~"✗ cancelled", lists:last(log(Id))),
    ?assertEqual({error, nothing_pending}, shikisha:allow(Id, Request)).

acp_slow(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"slow"}),
    until(fun() -> is_binary(maps:get(session_id, info(Id))) end),
    #{os_pid := OsPid, state := working} = info(Id),
    ?assertEqual([~"> slow"], log(Id)),
    ok = shikisha:interrupt(Id),
    _ = state(Id, idle),
    ?assertEqual([~"> slow", ~"thinking", ~"✗ cancelled"], log(Id)),
    ?assert(alive(OsPid)),
    %% Interrupted before the agent has a session, the prompt never goes.
    {ok, Early} = shikisha:start_session(#{agent => opencode, prompt => ~"slow"}),
    ok = shikisha:interrupt(Early),
    #{turns := 0} = state(Early, idle),
    ?assertEqual([~"> slow", ~"✗ cancelled"], log(Early)),
    ok = shikisha:send(Early, ~"hi"),
    until(fun() -> lists:member(~"echo: hi", log(Early)) end),
    ?assertNot(lists:member(~"thinking", log(Early))).

%% What the agent asks for and no operator may answer is refused for it: a
%% permission that could only be given for good, a file of the machine.
acp_refusals(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"always"}),
    #{pending := []} = state(Id, idle),
    ?assert(
        lists:member(
            ~"! the agent asked for something no operator can allow once, refused", log(Id)
        )
    ),
    ?assert(lists:member(~"9 no", log(Id))),
    ok = shikisha:send(Id, ~"read"),
    until(fun() -> lists:member(~"no files", log(Id)) end),
    ok = shikisha:send(Id, ~"bare"),
    #{pending := [#{id := Bare, tool := ~"tool"}]} = state(Id, awaiting_permission),
    ok = shikisha:allow(Id, Bare),
    _ = state(Id, idle),
    ok = shikisha:send(Id, ~"fail"),
    until(fun() -> lists:member(~"  ⎿ error: exit 1…", log(Id)) end),
    ok = shikisha:send(Id, ~"refuse"),
    until(fun() -> lists:last(log(Id)) =:= ~"✗ refusal" end),
    ok = shikisha:send(Id, ~"broken"),
    until(fun() -> lists:last(log(Id)) =:= ~"✗ Internal error" end),
    ok = shikisha:send(Id, ~"noise"),
    until(fun() -> lists:member(~"! warning: not json", log(Id)) end),
    _ = state(Id, idle).

%% An agent that died is started again and takes its session up.
acp_resume(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"hi"}),
    #{os_pid := First, session_id := Session} = state(Id, idle),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ?assert(lists:member(~"! opencode exited with status 7, resumed", log(Id))),
    ok = shikisha:send(Id, ~"back"),
    until(fun() -> lists:member(~"echo: back", log(Id)) end),
    #{os_pid := Second, session_id := Session, restarts := 0} = state(Id, idle),
    ?assertNotEqual(First, Second),
    ?assertNot(said(Id, ~"a new one")).

%% One that can only load a session tells it again from the start, and that
%% is not logged a second time. What it says the session had cost by then is
%% not counted a second time either.
acp_load(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => vibe, prompt => ~"hi"}),
    #{session_id := Session, cost := 0.01} = state(Id, idle),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ok = shikisha:send(Id, ~"back"),
    until(fun() -> lists:member(~"echo: back", log(Id)) end),
    #{session_id := Session, cost := Cost} = state(Id, idle),
    ?assert(Cost > 0.019 andalso Cost < 0.021),
    ?assertNot(said(Id, ~"a new one")),
    ?assertNot(lists:member(~"old answer", log(Id))),
    ?assertNot(lists:member(~"old words", log(Id))).

%% An agent that opens no session says why each time it is asked.
acp_locked(Config) ->
    Acp = filename:join(config(data_dir, Config), "fake_acp"),
    with(vibe_cmd, ["escript", Acp, "--locked"], fun() ->
        {ok, Id} = shikisha:start_session(#{agent => vibe, prompt => ~"hi"}),
        #{session_id := undefined, turns := 0} = state(Id, idle),
        ?assertEqual([~"> hi", ~"✗ Authentication required"], log(Id)),
        ok = shikisha:send(Id, ~"again"),
        until(fun() -> length(log(Id)) =:= 4 end),
        ?assertEqual(~"✗ Authentication required", lists:last(log(Id))),
        ?assertMatch(#{state := idle}, info(Id))
    end).

%% The modes of such an agent are its own. The one it is in is shown, and
%% none is set from here.
acp_modes(_Config) ->
    ?assertEqual(
        {error, invalid_mode}, shikisha:start_session(#{agent => opencode, mode => ~"plan"})
    ),
    ?assertEqual(
        {error, invalid_mode},
        shikisha:start_session(#{agent => opencode, mode => ~"auto-approve"})
    ),
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"plan"}),
    #{mode := ~"plan"} = state(Id, idle),
    ?assert(lists:member(~"· mode plan", log(Id))),
    ?assertEqual({error, invalid_mode}, shikisha:mode(Id, ~"auto-approve")),
    ?assertEqual({error, invalid_mode}, shikisha:mode(Id, ~"plan")).

%% Where the modes of an agent are known, an operator may pick one that
%% asks. The agent is told before the first prompt, and again when it was
%% started anew and opens in another mode.
acp_mode(_Config) ->
    ?assertEqual({error, invalid_mode}, start(#{agent => vibe, mode => ~"auto-approve"})),
    ?assertEqual({error, invalid_mode}, start(#{agent => vibe, mode => ~"plan"})),
    {ok, Id} = shikisha:start_session(#{agent => vibe, mode => ~"ask", prompt => ~"mode"}),
    #{mode := ~"ask"} = state(Id, idle),
    ?assert(lists:member(~"in mode ask", log(Id))),
    ok = shikisha:mode(Id, ~"accept-edits"),
    until(fun() -> maps:get(mode, info(Id)) =:= ~"accept-edits" end),
    ?assertEqual({error, invalid_mode}, shikisha:mode(Id, ~"auto-approve")),
    ok = shikisha:mode(Id, ~"smart-approve"),
    until(fun() -> maps:get(mode, info(Id)) =:= ~"smart-approve" end),
    ok = shikisha:mode(Id, ~"ask"),
    until(fun() -> maps:get(mode, info(Id)) =:= ~"ask" end),
    %% The agent comes back in the mode it starts in, and is told again.
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ok = shikisha:send(Id, ~"mode"),
    until(fun() -> length([Line || Line <- log(Id), Line =:= ~"in mode ask"]) =:= 2 end),
    ?assertNot(lists:member(~"in mode accept-edits", log(Id))),
    #{mode := ~"ask"} = state(Id, idle).

%% An agent that moves itself to a mode that asks for less is shown in it,
%% and is told the mode the operator picked when it is started anew.
acp_mode_kept(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => vibe, mode => ~"ask", prompt => ~"loosen"}),
    #{mode := ~"accept-edits"} = state(Id, idle),
    {ok, Pid} = shikisha_fleet:pid(Id),
    ?assertMatch({idle, #{wanted := ~"ask"}}, sys:get_state(Pid)),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ok = shikisha:send(Id, ~"mode"),
    until(fun() -> lists:member(~"in mode ask", log(Id)) end),
    #{mode := ~"ask"} = state(Id, idle).

%% An agent is given only a model listed for it, set once its session is
%% open and again when it is started anew.
acp_model(_Config) ->
    ?assertEqual({error, invalid_model}, start(#{agent => vibe, model => ~"fake-small"})),
    ok = application:set_env(shikisha, models, #{vibe => [~"fake-small", ~"fake-huge"]}),
    ?assertEqual({error, invalid_model}, start(#{agent => vibe, model => ~"fake-large"})),
    {ok, Id} = shikisha:start_session(#{agent => vibe, model => ~"fake-small", prompt => ~"model?"}),
    #{model := ~"fake-small"} = state(Id, idle),
    ?assert(said(Id, ~"fake-small")),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ok = shikisha:send(Id, ~"model?"),
    until(fun() -> length([Line || Line <- log(Id), Line =:= ~"fake-small"]) =:= 2 end),
    ?assertNot(said(Id, ~"fake-default")),
    {ok, Plain} = shikisha:start_session(#{agent => vibe, prompt => ~"model?"}),
    #{model := ~"fake-default"} = state(Plain, idle).

%% A model the agent will not switch to gets no prompt on the one it has,
%% and the session shows the one it is on.
acp_model_refused(_Config) ->
    ok = application:set_env(shikisha, models, #{vibe => [~"fake-huge"]}),
    {ok, Id} = shikisha:start_session(#{agent => vibe, model => ~"fake-huge", prompt => ~"hi"}),
    #{turns := 0, model := ~"fake-default"} = state(Id, idle),
    ?assertEqual(~"✗ the agent did not change its model: Unknown model", lists:last(log(Id))),
    ?assertNot(said(Id, ~"echo: hi")).

%% A model the agent refused is asked for again before the next prompt,
%% which runs once the agent takes it, and never on the model it was on.
acp_model_late(_Config) ->
    ok = application:set_env(shikisha, models, #{vibe => [~"fake-late"]}),
    {ok, Id} = shikisha:start_session(#{agent => vibe, model => ~"fake-late", prompt => ~"model?"}),
    #{turns := 0, ended := dropped} = state(Id, idle),
    ?assertEqual(
        ~"✗ the agent did not change its model: model not found yet", lists:last(log(Id))
    ),
    ok = shikisha:send(Id, ~"model?"),
    until(fun() -> said(Id, ~"fake-late") end),
    #{turns := 1, model := ~"fake-late", ended := ran} = state(Id, idle),
    ?assertNot(said(Id, ~"fake-default")).

%% An agent that does not take the mode gets no prompt in the one it has,
%% and what the operator picked is still what the session asks for.
acp_mode_refused(Config) ->
    Acp = filename:join(config(data_dir, Config), "fake_acp"),
    with(vibe_cmd, ["escript", Acp, "--fixed"], fun() ->
        {ok, Id} = shikisha:start_session(#{agent => vibe, mode => ~"ask", prompt => ~"hi"}),
        #{turns := 0, mode := ~"accept-edits"} = state(Id, idle),
        ?assertEqual(
            ~"✗ the agent did not change its mode: Invalid params", lists:last(log(Id))
        ),
        ?assertNot(said(Id, ~"echo: hi")),
        {ok, Pid} = shikisha_fleet:pid(Id),
        ?assertMatch({idle, #{wanted := ~"ask"}}, sys:get_state(Pid))
    end).

%% A prompt that comes while the agent takes its session up again waits
%% until it has. The agent of this case refuses the session when it does not.
acp_late(Config) ->
    Acp = filename:join(config(data_dir, Config), "fake_acp"),
    with(vibe_cmd, ["escript", Acp, "--load", "--late"], fun() ->
        {ok, Id} = shikisha:start_session(#{agent => vibe, prompt => ~"hi"}),
        #{session_id := Session} = state(Id, idle),
        ok = shikisha:send(Id, ~"crash"),
        until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
        timer:sleep(700),
        ok = shikisha:send(Id, ~"back"),
        until(fun() -> lists:member(~"echo: back", log(Id)) end),
        #{session_id := Session} = state(Id, idle),
        ?assertNot(said(Id, ~"before the session was open"))
    end).

%% What the runs of an agent cost is added up as far as money goes, and a
%% sum beyond that is not shown.
acp_cost(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"rich"}),
    #{cost := 9.0e8} = state(Id, idle),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ok = shikisha:send(Id, ~"rich"),
    until(fun() -> maps:get(turns, info(Id)) =:= 2 end),
    #{cost := 9.0e8} = state(Id, idle).

%% What a call runs may come after the call was named, and a message with an
%% id of its own is not part of the one before.
acp_told(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"lazy"}),
    #{pending := [#{id := Request, tool := ~"bash", summary := ~"make"}]} =
        state(Id, awaiting_permission),
    ?assert(lists:member(~"▸ bash  make", log(Id))),
    ?assertNot(said(Id, ~"bash {}")),
    ok = shikisha:allow(Id, Request),
    _ = state(Id, idle),
    ok = shikisha:send(Id, ~"parts"),
    until(fun() -> lists:member(~"second message", log(Id)) end),
    ?assert(lists:member(~"first message", log(Id))).

%% What the agent writes to stderr goes nowhere, and never to a terminal.
acp_stderr(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"stderr"}),
    _ = state(Id, idle),
    ?assert(lists:member(~"stderr closed", log(Id))),
    ?assertNot(said(Id, ~"from the agent")).

%% A line longer than any message is left out, and the session goes on.
acp_long_line(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"huge"}),
    #{turns := 1} = state(Id, idle),
    ?assert(lists:member(~"! a line too long to read was left out", log(Id))),
    ?assert(lists:member(~"after huge", log(Id))),
    ?assert(lists:all(fun(Line) when is_binary(Line) -> byte_size(Line) < 1000 end, log(Id))).

%% An agent whose port closed and that does not leave when asked to is
%% ended all the same, before another one takes its session up.
acp_deaf(Config) ->
    Acp = filename:join(config(data_dir, Config), "fake_acp"),
    with(opencode_cmd, ["escript", Acp, "--resume", "--stubborn"], fun() ->
        {ok, Id} = shikisha:start_session(#{agent => opencode, prompt => ~"hi"}),
        #{os_pid := OsPid} = state(Id, idle),
        {ok, Pid} = shikisha_fleet:pid(Id),
        {idle, #{port := Port}} = sys:get_state(Pid),
        Pid ! {'EXIT', Port, epipe},
        until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
        until(fun() -> not alive(OsPid) end),
        ?assert(lists:member(~"! opencode closed its input, resumed", log(Id)))
    end).

acp_stop_kills(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => vibe, prompt => ~"slow"}),
    #{os_pid := OsPid} = state(Id, working),
    ?assert(alive(OsPid)),
    ok = shikisha:stop_session(Id),
    until(fun() -> not alive(OsPid) end).

%% pi is a session like any other once its gate is loaded: what it is in and
%% the model it is on are asked first, and nobody sees that.
pi_echo(Config) ->
    {ok, Id} = shikisha:start_session(#{agent => pi, prompt => ~"hi"}),
    #{
        agent := pi,
        session_id := <<"pi-", _/binary>>,
        model := ~"fake/default",
        mode := ~"ask",
        turns := 1,
        cost := 0.01,
        tokens := 40
    } = state(Id, idle),
    ?assertEqual([~"> hi", ~"echo: hi", ~"✓ done"], log(Id)),
    {ok, Text} = file:read_file(filename:join(config(priv_dir, Config), "pi-gate.ts")),
    ?assertNotEqual(nomatch, binary:match(Text, ~"ctx.ui.confirm")),
    ?assertEqual({error, invalid_mode}, start(#{agent => pi, mode => ~"yolo"})),
    {ok, Quota} = shikisha:start_session(#{agent => pi, prompt => ~"quota"}),
    #{ended := quota} = state(Quota, idle),
    ?assertEqual(#{quota => true}, maps:with([quota], entry(Quota))),
    ok = shikisha:send(Quota, ~"hi"),
    #{ended := ran} = state(Quota, idle),
    ?assertEqual(#{}, maps:with([quota], entry(Quota))).

%% The gate's question is a request the operator answers by its name.
pi_allow(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => pi, prompt => ~"perm"}),
    #{pending := [#{id := Request, tool := ~"bash", summary := ~"touch x"}]} =
        state(Id, awaiting_permission),
    ?assertEqual({error, another_request}, shikisha:allow(Id, ~"gate-1")),
    ok = shikisha:allow(Id, Request),
    _ = state(Id, idle),
    ?assert(lists:member(~"allowed", log(Id))).

pi_deny(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => pi, prompt => ~"perm"}),
    ok = shikisha:deny(Id, asked(Id), ~"not today"),
    _ = state(Id, idle),
    ?assert(lists:member(~"denied", log(Id))),
    ?assertNot(lists:member(~"allowed", log(Id))).

%% An interrupt cancels the question, then the run.
pi_interrupt(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => pi, prompt => ~"perm"}),
    Request = asked(Id),
    ok = shikisha:interrupt(Id),
    #{pending := []} = state(Id, idle),
    ?assertEqual(~"✗ cancelled", lists:last(log(Id))),
    ?assertEqual({error, nothing_pending}, shikisha:allow(Id, Request)),
    ok = shikisha:send(Id, ~"slow"),
    _ = state(Id, working),
    ok = shikisha:interrupt(Id),
    _ = state(Id, idle),
    ?assertEqual(~"✗ cancelled", lists:last(log(Id))).

%% pi started again takes the conversation up by its id.
pi_resume(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => pi, prompt => ~"hi"}),
    #{os_pid := First, session_id := Session} = state(Id, idle),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ok = shikisha:send(Id, ~"back"),
    until(fun() -> lists:member(~"echo: back", log(Id)) end),
    #{os_pid := Second, session_id := Session} = state(Id, idle),
    ?assertNotEqual(First, Second),
    ?assertNot(said(Id, ~"a new one")).

%% One it no longer has, it starts again under the same id. That is told.
pi_forgets(Config) ->
    Pi = filename:join(config(data_dir, Config), "fake_pi"),
    with(pi_cmd, ["escript", Pi, "--forgets"], fun() ->
        {ok, Id} = shikisha:start_session(#{agent => pi, prompt => ~"hi"}),
        _ = state(Id, idle),
        ok = shikisha:send(Id, ~"crash"),
        until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
        ok = shikisha:send(Id, ~"back"),
        until(fun() -> lists:member(~"echo: back", log(Id)) end),
        ?assert(said(Id, ~"pi did not have the conversation"))
    end).

%% A pi that did not load the gate would run every call: it is given no
%% prompt, and says why each time it is asked.
pi_ungated(Config) ->
    Pi = filename:join(config(data_dir, Config), "fake_pi"),
    with(pi_cmd, ["escript", Pi, "--ungated"], fun() ->
        {ok, Id} = shikisha:start_session(#{agent => pi, prompt => ~"hi"}),
        #{turns := 0} = state(Id, idle),
        Refused = ~"✗ the permission gate did not load, pi was given no prompt",
        ?assertEqual([~"> hi", Refused], log(Id)),
        ok = shikisha:send(Id, ~"again"),
        until(fun() -> length(log(Id)) =:= 4 end),
        ?assertEqual(Refused, lists:last(log(Id))),
        ?assertNot(said(Id, ~"echo"))
    end).

pi_model(_Config) ->
    ?assertEqual({error, invalid_model}, start(#{agent => pi, model => ~"fake/small"})),
    ok = application:set_env(shikisha, models, #{pi => [~"fake/small"]}),
    {ok, Id} = shikisha:start_session(#{agent => pi, model => ~"fake/small", prompt => ~"model?"}),
    #{model := ~"fake/small"} = state(Id, idle),
    ?assert(said(Id, ~"fake/small")),
    ok = shikisha:send(Id, ~"crash"),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    ok = shikisha:send(Id, ~"model?"),
    until(fun() -> length([Line || Line <- log(Id), Line =:= ~"fake/small"]) =:= 2 end),
    ?assertNot(said(Id, ~"fake/default")).

pi_model_refused(_Config) ->
    ok = application:set_env(shikisha, models, #{pi => [~"fake/nope"]}),
    {ok, Id} = shikisha:start_session(#{agent => pi, model => ~"fake/nope", prompt => ~"hi"}),
    #{turns := 0, model := ~"fake/default"} = state(Id, idle),
    ?assertEqual(
        ~"✗ pi did not change its model: Model not found: fake/nope", lists:last(log(Id))
    ),
    ?assertNot(said(Id, ~"echo: hi")).

pi_stop_kills(_Config) ->
    {ok, Id} = shikisha:start_session(#{agent => pi, prompt => ~"slow"}),
    #{os_pid := OsPid} = state(Id, working),
    ?assert(alive(OsPid)),
    ok = shikisha:stop_session(Id),
    until(fun() -> not alive(OsPid) end).

invalid_agent(_Config) ->
    ?assertEqual({error, invalid_agent}, start(#{agent => nobody})),
    ?assertEqual({error, invalid_agent}, start(#{agent => shikisha_acp})),
    ?assertEqual({error, invalid_agent}, start(#{agent => ~"shikisha_claude"})),
    ?assertEqual({error, invalid_agent}, start(#{agent => {claude}})).

%% A port can close with no exit status, as it does when the CLI no longer
%% reads. The session then has a CLI it cannot use: it ends that one and
%% starts another.
closed_port(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    #{os_pid := OsPid} = state(Id, idle),
    {ok, Pid} = shikisha_fleet:pid(Id),
    {idle, #{port := Port}} = sys:get_state(Pid),
    Pid ! {'EXIT', Port, epipe},
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end),
    until(fun() -> not alive(OsPid) end),
    ?assert(lists:member(~"! claude closed its input, resumed", log(Id))),
    ok = shikisha:send(Id, ~"back"),
    until(fun() -> lists:member(~"echo: back", log(Id)) end).

%% Swaps the driver of a running session for the one of the tests.
counting(Id) ->
    {ok, Pid} = shikisha_fleet:pid(Id),
    _ = sys:replace_state(Pid, fun({State, #{} = Data}) ->
        {State, Data#{driver := shikisha_counting_driver, dstate := 0}}
    end),
    Pid.

%% Runs a case with another command for an agent, and puts the old one back.
with(Setting, Command, Case) ->
    {ok, Usual} = application:get_env(shikisha, Setting),
    ok = application:set_env(shikisha, Setting, Command),
    try
        Case()
    after
        application:set_env(shikisha, Setting, Usual)
    end.

pending(Id) ->
    maps:get(pending, info(Id)).

said(Id, Words) ->
    lists:any(
        fun(Line) when is_binary(Line) -> binary:match(Line, Words) =/= nomatch end, log(Id)
    ).

%% Without specs these come back untyped, which is what a test wants: it
%% matches on the one shape it expects, or passes a value the spec forbids.
info(Id) ->
    shikisha:info(Id).

entry(Id) ->
    {ok, Pid} = shikisha_fleet:pid(Id),
    shikisha_session:request(Pid, entry).

%% A plan flow in a repository of its own: opencode writes, vibe reviews,
%% and the review accepts.
%% A flow that comes to its gate is told to the operator by the command the
%% `notify` setting names, with a title and a body as its last arguments.
notify(Config) ->
    Out = filename:join(config(priv_dir, Config), "notified"),
    Script = filename:join(config(priv_dir, Config), "notify.sh"),
    ok = file:write_file(Script, [
        "#!/bin/sh\nprintf '%s|%s|%s\\n' \"$1\" \"$2\" \"$3\" >> ", Out, "\n"
    ]),
    ok = file:change_mode(Script, 8#755),
    ok = application:set_env(shikisha, notify, [Script, "-x"]),
    try
        Repo = repo(Config, "notify"),
        {ok, Flow} = shikisha:start_flow(#{cwd => Repo, task => ~"add x"}),
        _ = flow(Flow, at_gate),
        Gate = iolist_to_binary(
            io_lib:format("-x|shikisha: flow ~b is at its gate|/", [Flow])
        ),
        until(fun() ->
            case file:read_file(Out) of
                {ok, Told} -> binary:match(Told, Gate) =/= nomatch;
                {error, _} -> false
            end
        end),
        ok = shikisha:decide(Flow, {reject, ~"done"})
    after
        application:unset_env(shikisha, notify)
    end,
    until(fun() -> shikisha:sessions() =:= [] end).

flow_accept(Config) ->
    Repo = repo(Config, "accept"),
    {ok, Flow} = shikisha:start_flow(#{cwd => Repo, task => ~"add x"}),
    #{
        round := 1,
        reason := accepted,
        dir := Dir,
        home := Home,
        sessions := #{author := A, reviewer := R}
    } =
        flow(Flow, at_gate),
    #{agent := opencode} = info(A),
    #{agent := vibe, mode := ~"ask"} = info(R),
    {ok, ~"a plan\n"} = file:read_file(filename:join(Dir, "plan-1.md")),
    {ok, Review} = file:read_file(filename:join(Dir, "review-1.md")),
    accept = shikisha_flow:verdict(Review),
    Events = events(Home),
    [~"started", ~"step", ~"written", ~"step", ~"written", ~"verdict", ~"gate"] =
        [Event || #{~"event" := Event} <- Events],
    [_, _, #{~"file" := ~"plan-1.md", ~"sha256" := Sha} | _] = Events,
    ?assertEqual(64, byte_size(Sha)),
    {ok, Exclude} = file:read_file(filename:join([Repo, ".git", "info", "exclude"])),
    ?assertEqual(~"# kept\n.shikisha/\n", Exclude),
    %% A file is served by its name, and only one the flow has read.
    #{files := [~"plan-1.md", ~"review-1.md"]} = shikisha:flow(Flow),
    {ok, ~"a plan\n"} = shikisha:flow_file(Flow, ~"plan-1.md"),
    {error, no_file} = shikisha:flow_file(Flow, ~"events.jsonl"),
    {error, no_file} = shikisha:flow_file(Flow, ~"../review-1.md"),
    {error, no_flow} = shikisha:flow_file(Flow + 1000, ~"plan-1.md"),
    {error, no_flow} = shikisha:decide(Flow + 1000, approve),
    ok = shikisha:decide(Flow, approve),
    #{reason := approved, sessions := Closed} = flow(Flow, done),
    ?assertEqual(#{}, Closed),
    until(fun() -> shikisha:sessions() =:= [] end),
    {error, ended} = shikisha:decide(Flow, approve).

%% Berget quota during authoring hands the same plan to the pinned Vibe
%% fallback. Both roles then use one model family, so the gate is manual.
flow_fallback_author(Config) ->
    Berget = ~"berget/zai-org/GLM-5.3-Flash",
    Mistral = ~"mistral-5-0-flash",
    ok = application:set_env(shikisha, models, #{pi => [Berget], vibe => [Mistral]}),
    ok = application:set_env(shikisha, flow_fallback, #{agent => vibe, model => Mistral}),
    Out = filename:join(config(priv_dir, Config), "fallback-notified"),
    Script = filename:join(config(priv_dir, Config), "fallback-notify.sh"),
    ok = file:write_file(Script, [
        "#!/bin/sh\nprintf '%s|%s|%s\\n' \"$1\" \"$2\" \"$3\" >> ", Out, "\n"
    ]),
    ok = file:change_mode(Script, 8#755),
    ok = application:set_env(shikisha, notify, [Script, "-x"]),
    Repo = repo(Config, "fallback-author"),
    %% The inherited reviewer mode is valid for Claude but not for Vibe.
    %% The handoff clears it instead of refusing the fallback as invalid_mode.
    {ok, Flow} = shikisha:start_flow(#{
        cwd => Repo,
        task => ~"add x BERGET_QUOTA",
        author => <<"pi:", Berget/binary>>,
        reviewer => #{~"agent" => ~"claude", ~"mode" => ~"default"}
    }),
    Before = flow(Flow, authoring),
    #{
        cwd := Tree,
        dir := Dir,
        home := Home,
        author := pi,
        reviewer := claude,
        models := #{author := Berget, reviewer := <<>>},
        sessions := #{author := Old}
    } = Before,
    #{agent := pi, model := Berget, cwd := Tree} = info(Old),
    After = flow(Flow, at_gate),
    #{
        reason := manual_review,
        fallback := quota,
        author := vibe,
        reviewer := vibe,
        models := #{author := Mistral, reviewer := Mistral},
        sessions := #{},
        cwd := Tree,
        dir := Dir,
        home := Home,
        order := held
    } = After,
    Steps = [Event || #{~"event" := ~"step"} = Event <- events(Home)],
    [
        #{
            ~"role" := ~"author",
            ~"agent" := ~"pi",
            ~"model" := Berget,
            ~"session" := Old
        },
        #{
            ~"role" := ~"author",
            ~"agent" := ~"vibe",
            ~"model" := Mistral,
            ~"session" := New
        },
        #{~"role" := ~"reviewer", ~"agent" := ~"vibe", ~"model" := Mistral}
    ] = Steps,
    ?assertNotEqual(Old, New),
    until(fun() ->
        case sys:get_state(shikisha_flows) of
            #{saved := Saved} when is_map(Saved) ->
                case maps:get(Flow, Saved, none) of
                    #{
                        state := at_gate,
                        reason := manual_review,
                        fallback := quota,
                        fallback_seen := Seen,
                        agents := #{author := vibe, reviewer := vibe},
                        models := #{author := Mistral, reviewer := Mistral},
                        modes := #{},
                        sessions := #{}
                    } when is_binary(Seen) ->
                        true;
                    _ ->
                        false
                end;
            _ ->
                false
        end
    end),
    #{id := Flow} =
        Entry =
        case sys:get_state(shikisha_flows) of
            #{saved := SavedNow} when is_map(SavedNow) ->
                case maps:get(Flow, SavedNow, none) of
                    #{id := Flow} = SavedEntry ->
                        shikisha_flow:saved(at_gate, SavedEntry);
                    _ ->
                        none
                end;
            _ ->
                none
        end,
    Working = Entry#{
        state => authoring,
        reason => none,
        sessions => #{author => Old},
        step => #{
            role => author,
            session => Old,
            turns => 0,
            file => bin(filename:join(Dir, ~"plan-1.md")),
            nudged => false,
            prompt => ~"add x"
        }
    },
    [Decoded] = shikisha_flow_store:decode(
        iolist_to_binary(shikisha_flow_store:encode([Working]))
    ),
    {ok, authoring, Resumed, [_ | _]} = shikisha_flow:init({Flow, #{resume => Decoded}}),
    ?assertEqual(quota, maps:get(fallback, Resumed)),
    Invalid = Decoded#{
        state => at_gate,
        reason => manual_review,
        sessions => #{},
        step => none,
        models => #{author => ~"mistral-5-0-nano", reviewer => Mistral},
        home => <<>>,
        dir => <<>>
    },
    {ok, at_gate, Refused, []} = shikisha_flow:init({Flow, #{resume => Invalid}}),
    ?assertEqual(manual_review, maps:get(reason, Refused)),
    Gate = iolist_to_binary(
        io_lib:format("-x|shikisha: flow ~b is at its gate|/", [Flow])
    ),
    until(fun() ->
        case file:read_file(Out) of
            {ok, Told} -> binary:match(Told, Gate) =/= nomatch;
            {error, _} -> false
        end
    end),
    ?assertEqual({error, manual_review}, shikisha:decide(Flow, approve)),
    ?assertEqual({error, manual_review}, shikisha:decide(Flow, {back, ~"again"})),
    ok = shikisha:decide(Flow, {reject, ~"done"}),
    #{reason := rejected} = flow(Flow, rejected),
    until(fun() -> shikisha:sessions() =:= [] end).

%% Berget quota during review keeps the Vibe author and its plan. Only the
%% reviewer changes provider, and the same-family review is held for Daniel.
flow_fallback_reviewer(Config) ->
    Berget = ~"berget/zai-org/GLM-5.3-Flash",
    Mistral = ~"mistral-5-0-flash",
    ok = application:set_env(shikisha, models, #{pi => [Berget], vibe => [Mistral]}),
    ok = application:set_env(shikisha, flow_fallback, #{agent => vibe, model => Mistral}),
    Repo = repo(Config, "fallback-reviewer"),
    {ok, Flow} = shikisha:start_flow(#{
        cwd => Repo,
        task => ~"add x BERGET_QUOTA",
        author => <<"vibe:", Mistral/binary>>,
        reviewer => <<"pi:", Berget/binary>>
    }),
    Before = flow(Flow, reviewing),
    #{
        cwd := Tree,
        dir := Dir,
        home := Home,
        author := vibe,
        reviewer := pi,
        models := #{author := Mistral, reviewer := Berget},
        sessions := #{author := Author, reviewer := Old}
    } = Before,
    After = flow(Flow, at_gate),
    #{
        reason := manual_review,
        fallback := quota,
        author := vibe,
        reviewer := vibe,
        models := #{author := Mistral, reviewer := Mistral},
        sessions := #{},
        cwd := Tree,
        dir := Dir,
        home := Home,
        order := held
    } = After,
    Steps = [Event || #{~"event" := ~"step"} = Event <- events(Home)],
    [
        #{~"role" := ~"author", ~"agent" := ~"vibe", ~"model" := Mistral, ~"session" := Author},
        #{~"role" := ~"reviewer", ~"agent" := ~"pi", ~"model" := Berget, ~"session" := Old},
        #{~"role" := ~"reviewer", ~"agent" := ~"vibe", ~"model" := Mistral, ~"session" := New}
    ] = Steps,
    ?assertNotEqual(Old, New),
    {ok, ~"a plan\n"} = file:read_file(filename:join(Dir, "plan-1.md")),
    {ok, Review} = file:read_file(filename:join(Dir, "review-1.md")),
    accept = shikisha_flow:verdict(Review),
    ?assertEqual({error, manual_review}, shikisha:decide(Flow, approve)),
    ?assertEqual({error, manual_review}, shikisha:decide(Flow, {back, ~"again"})),
    ok = shikisha:decide(Flow, {reject, ~"done"}),
    #{reason := rejected} = flow(Flow, rejected),
    until(fun() -> shikisha:sessions() =:= [] end).

%% A conductor whose Berget quota ends hands its own proposal turn to Vibe.
%% The degraded proposal cannot be approved into a child flow.
flow_fallback_conductor(Config) ->
    Berget = ~"berget/zai-org/GLM-5.3-Flash",
    Mistral = ~"mistral-5-0-flash",
    ok = application:set_env(shikisha, models, #{pi => [Berget], vibe => [Mistral]}),
    ok = application:set_env(shikisha, flow_fallback, #{agent => vibe, model => Mistral}),
    ok = application:set_env(shikisha, conductor, #{agent => pi, model => Berget}),
    Repo = git_repo(Config, "fallback-conductor"),
    {ok, Flow} = shikisha:start_flow(#{
        kind => conduct, cwd => Repo, task => ~"propose BERGET_QUOTA"
    }),
    Before = flow(Flow, talking),
    #{
        cwd := Tree,
        dir := Dir,
        home := Home,
        author := pi,
        reviewer := pi,
        models := #{author := Berget, reviewer := Berget},
        sessions := #{author := Old}
    } = Before,
    After = flow(Flow, at_gate),
    #{
        reason := manual_review,
        fallback := quota,
        author := vibe,
        reviewer := vibe,
        models := #{author := Mistral, reviewer := Mistral},
        sessions := #{},
        cwd := Tree,
        dir := Dir,
        home := Home,
        order := held,
        proposal := #{kind := build, size := small, title := ~"add x"}
    } = After,
    Steps = [Event || #{~"event" := ~"step"} = Event <- events(Home)],
    [
        #{~"role" := ~"author", ~"agent" := ~"pi", ~"model" := Berget, ~"session" := Old},
        #{~"role" := ~"author", ~"agent" := ~"vibe", ~"model" := Mistral, ~"session" := New}
    ] = Steps,
    ?assertNotEqual(Old, New),
    {ok, Proposal} = file:read_file(filename:join(Dir, "proposal.md")),
    ?assertNotEqual(nomatch, binary:match(Proposal, ~"KIND: build\n")),
    ?assertEqual({error, manual_review}, shikisha:decide(Flow, approve)),
    ?assertEqual({error, manual_review}, shikisha:decide(Flow, {back, ~"again"})),
    ?assertEqual(
        [],
        [Id || #{id := Id, parent := Parent} <- shikisha:flows(), Parent =:= Flow]
    ),
    ok = shikisha:decide(Flow, {reject, ~"done"}),
    #{reason := rejected} = flow(Flow, rejected),
    until(fun() -> shikisha:sessions() =:= [] end).

%% A build failover keeps its worktree, branch, base and local commit. The
%% degraded gate cannot push, open a pull request, or call gh at all.
flow_fallback_build(Config) ->
    Berget = ~"berget/zai-org/GLM-5.3-Flash",
    Mistral = ~"mistral-5-0-flash",
    ok = application:set_env(shikisha, models, #{pi => [Berget], vibe => [Mistral]}),
    ok = application:set_env(shikisha, flow_fallback, #{agent => vibe, model => Mistral}),
    Called = filename:join(config(priv_dir, Config), "fallback-build-gh-called"),
    Gh = filename:join(config(priv_dir, Config), "fallback-build-gh"),
    ok = file:write_file(Gh, ["#!/bin/sh\nprintf 'called\\n' >> ", Called, "\nexit 97\n"]),
    ok = file:change_mode(Gh, 8#755),
    with(gh_cmd, [Gh], fun() ->
        Origin = git_repo(Config, "fallback-build-origin"),
        Clone = bin(filename:join(config(priv_dir, Config), "fallback-build-clone")),
        _ = sh(["git clone -q ", Origin, " ", Clone]),
        github(Clone, Origin),
        {ok, Flow} = shikisha:start_flow(#{
            kind => build,
            cwd => Clone,
            task => ~"add x BERGET_QUOTA",
            author => <<"pi:", Berget/binary>>,
            reviewer => <<"vibe:", Mistral/binary>>
        }),
        Before = flow(Flow, authoring),
        #{
            cwd := Tree,
            dir := Dir,
            home := Home,
            branch := Branch,
            base := Base,
            author := pi,
            reviewer := vibe,
            models := #{author := Berget, reviewer := Mistral},
            sessions := #{author := Old}
        } = Before,
        BaseHead = git(Tree, "rev-parse HEAD"),
        After = flow(Flow, at_gate),
        #{
            reason := manual_review,
            fallback := quota,
            author := vibe,
            reviewer := vibe,
            models := #{author := Mistral, reviewer := Mistral},
            sessions := #{},
            cwd := Tree,
            dir := Dir,
            home := Home,
            branch := Branch,
            base := Base,
            order := held,
            files := Files
        } = After,
        Steps = [Event || #{~"event" := ~"step"} = Event <- events(Home)],
        [
            #{~"role" := ~"author", ~"agent" := ~"pi", ~"model" := Berget, ~"session" := Old},
            #{~"role" := ~"author", ~"agent" := ~"vibe", ~"model" := Mistral},
            #{~"role" := ~"reviewer", ~"agent" := ~"vibe", ~"model" := Mistral}
        ] = Steps,
        {ok, ~"PR: feat: add x\na plan\n"} = file:read_file(filename:join(Dir, "report-1.md")),
        {ok, Review} = file:read_file(filename:join(Dir, "review-1.md")),
        accept = shikisha_flow:verdict(Review),
        {ok, _} = file:read_file(filename:join(Home, "diff-1.md")),
        ?assert(lists:member(~"report-1.md", Files)),
        ?assert(lists:member(~"diff-1.md", Files)),
        ?assert(lists:member(~"review-1.md", Files)),
        ?assertNot(lists:member(~"pr.md", Files)),
        Head = git(Tree, "rev-parse HEAD"),
        ?assertNotEqual(BaseHead, Head),
        ?assertEqual(BaseHead, git(Tree, "rev-parse HEAD~1")),
        ?assertEqual(Branch, git(Tree, "rev-parse --abbrev-ref HEAD")),
        ?assertEqual(<<>>, git(Tree, "status --porcelain")),
        ?assertMatch(
            <<"fatal", _/binary>>,
            git(Origin, ["rev-parse --verify --quiet ", Branch, " || echo fatal"])
        ),
        ?assertNot(filelib:is_file(Called)),
        ?assertEqual({error, manual_review}, shikisha:decide(Flow, approve)),
        ?assertEqual({error, manual_review}, shikisha:decide(Flow, {back, ~"again"})),
        ?assertNot(filelib:is_file(Called)),
        ok = shikisha:decide(Flow, {reject, ~"done"}),
        #{reason := rejected} = flow(Flow, rejected),
        ?assertEqual(Head, git(Tree, "rev-parse HEAD")),
        ?assertNot(filelib:is_file(Called)),
        until(fun() -> shikisha:sessions() =:= [] end)
    end).

flow_revise(Config) ->
    {ok, Flow} = shikisha:start_flow(#{cwd => repo(Config, "revise"), task => ~"revise once"}),
    #{round := 2, reason := accepted, dir := Dir} = flow(Flow, at_gate),
    {ok, _} = file:read_file(filename:join(Dir, "plan-2.md")),
    {ok, Review} = file:read_file(filename:join(Dir, "review-1.md")),
    revise = shikisha_flow:verdict(Review).

flow_back(Config) ->
    {ok, Flow} = shikisha:start_flow(#{cwd => repo(Config, "back"), task => ~"add x"}),
    #{round := 1} = flow(Flow, at_gate),
    {error, invalid_text} = shikisha:decide(Flow, {back, <<>>}),
    ok = shikisha:decide(Flow, {back, ~"more tests"}),
    #{
        round := 2,
        reason := accepted,
        dir := Dir,
        home := Home
    } = flow(Flow, at_gate),
    {ok, _} = file:read_file(filename:join(Dir, "plan-2.md")),
    [~"more tests"] = [Note || #{~"note" := Note} <- events(Home)].

flow_nudge(Config) ->
    {ok, Flow} = shikisha:start_flow(#{cwd => repo(Config, "nudge"), task => ~"lazy author"}),
    #{round := 1, reason := accepted, dir := Dir} = flow(Flow, at_gate),
    {ok, ~"a plan\n"} = file:read_file(filename:join(Dir, "plan-1.md")).

flow_rounds(Config) ->
    ok = application:set_env(shikisha, flow_rounds, 1),
    {ok, Flow} = shikisha:start_flow(#{cwd => repo(Config, "rounds"), task => ~"revise once"}),
    #{round := 1, reason := round_limit} = flow(Flow, at_gate).

%% A reviewer the daemon has no room for is waited for, not a failure: the
%% flow holds the step and goes on once a session can start. It can be
%% rejected while it waits.
flow_slot(Config) ->
    ok = application:set_env(shikisha, max_sessions, 1),
    {ok, Flow} = shikisha:start_flow(#{cwd => repo(Config, "slot"), task => ~"add x"}),
    #{
        reason := at_capacity,
        round := 1,
        dir := Dir,
        home := Home,
        sessions := Sessions
    } =
        flow(Flow, waiting),
    ?assertEqual([author], maps:keys(Sessions)),
    {error, not_at_gate} = shikisha:decide(Flow, approve),
    timer:sleep(6000),
    #{state := waiting} = shikisha:flow(Flow),
    [_] = [Event || #{~"event" := ~"waiting"} = Event <- events(Home)],
    ok = application:set_env(shikisha, max_sessions, 2),
    #{reason := accepted, sessions := #{reviewer := _}} = flow(Flow, at_gate),
    {ok, Review} = file:read_file(filename:join(Dir, "review-1.md")),
    accept = shikisha_flow:verdict(Review),
    ok = shikisha:decide(Flow, approve),
    _ = flow(Flow, done),
    until(fun() -> shikisha:sessions() =:= [] end),
    ok = application:set_env(shikisha, max_sessions, 1),
    {ok, Other} = shikisha:start_flow(#{cwd => repo(Config, "slot2"), task => ~"add y"}),
    _ = flow(Other, waiting),
    ok = shikisha:decide(Other, {reject, ~"not now"}),
    #{reason := rejected} = flow(Other, rejected),
    until(fun() -> shikisha:sessions() =:= [] end).

flow_reject(Config) ->
    {ok, Flow} = shikisha:start_flow(#{cwd => repo(Config, "reject"), task => ~"add x"}),
    _ = flow(Flow, at_gate),
    ok = shikisha:decide(Flow, {reject, ~"not now"}),
    #{reason := rejected} = flow(Flow, rejected),
    until(fun() -> shikisha:sessions() =:= [] end).

flow_refused(Config) ->
    Repo = repo(Config, "refused"),
    {error, same_family} = shikisha:start_flow(#{
        cwd => Repo, task => ~"x", author => vibe, reviewer => ~"vibe"
    }),
    {error, invalid_agent} = shikisha:start_flow(#{cwd => Repo, task => ~"x", author => ~"gpt"}),
    {error, {not_a_directory, _}} = shikisha:start_flow(#{cwd => ~"/no/such/dir", task => ~"x"}),
    {error, invalid_text} = shikisha:start_flow(#{cwd => Repo, task => <<>>}),
    [] = shikisha:sessions().

%% A flow from a session the operator talked the work through with: that
%% session writes the spec, the flow plans from it, and the session is not
%% the flow's to close.
flow_from(Config) ->
    Repo = repo(Config, "from"),
    {ok, Talk} = shikisha:start_session(#{agent => opencode, cwd => Repo}),
    _ = state(Talk, idle),
    {error, not_found} = shikisha:start_flow(#{from => Talk + 1000}),
    {ok, Flow} = shikisha:start_flow(#{from => Talk, reviewer => vibe}),
    #{
        round := 1,
        reason := accepted,
        dir := Dir,
        home := Home,
        from := Talk,
        sessions := Sessions
    } =
        flow(Flow, at_gate),
    ?assertNot(lists:member(Talk, maps:values(Sessions))),
    %% The session wrote the spec in its checkout; the plan was read in a
    %% worktree of the default branch, with the spec and the log copied in.
    <<Prefix:(byte_size(Repo))/binary, "-plan-", _/binary>> = Dir,
    ?assertEqual(Repo, Prefix),
    {ok, ~"a plan\n"} = file:read_file(filename:join(Home, "spec.md")),
    [~"started", ~"written", ~"snapshot", ~"step" | _] =
        [Event || #{~"event" := Event} <- events(Home)],
    {ok, _} = file:read_file(filename:join(Dir, "plan-1.md")),
    [~"spec.md", ~"plan-1.md", ~"review-1.md"] =
        [File || #{~"event" := ~"written", ~"file" := File} <- events(Home)],
    ok = shikisha:decide(Flow, approve),
    _ = flow(Flow, done),
    until(fun() -> [Id || #{id := Id} <- shikisha:sessions()] =:= [Talk] end).

%% A build in a worktree beside a clone: it starts from the remote's
%% default branch, and approving it ships it and closes its sessions.
flow_build(Config) ->
    Origin = git_repo(Config, "origin"),
    Clone = bin(filename:join(config(priv_dir, Config), "clone")),
    _ = sh(["git clone -q ", Origin, " ", Clone]),
    github(Clone, Origin),
    {ok, Flow} = shikisha:start_flow(#{kind => build, cwd => Clone, task => ~"add x"}),
    #{
        kind := build,
        round := 1,
        reason := accepted,
        cwd := Tree,
        dir := Dir,
        home := Home,
        branch := <<"flow/", _/binary>> = Branch
    } = flow(Flow, at_gate),
    <<Prefix:(byte_size(Clone))/binary, "-flow-", _/binary>> = Tree,
    ?assertEqual(Clone, Prefix),
    ?assertEqual(Branch, git(Tree, "rev-parse --abbrev-ref HEAD")),
    ?assertEqual(git(Clone, "rev-parse origin/HEAD"), git(Tree, "rev-parse HEAD~1")),
    {ok, ~"PR: feat: add x\na plan\n"} = file:read_file(filename:join(Dir, "report-1.md")),
    {ok, _} = file:read_file(filename:join(Home, "diff-1.md")),
    %% What the flow writes is in its own directory, where no agent writes.
    ?assertNot(filelib:is_file(filename:join(Dir, "diff-1.md"))),
    ?assertNot(filelib:is_file(filename:join(Dir, "events.jsonl"))),
    ?assertEqual(nomatch, binary:match(Home, Tree)),
    ?assertEqual(<<>>, git(Tree, "status --porcelain")),
    [~"started", ~"step", ~"written", ~"diff", ~"step", ~"written", ~"verdict", ~"gate"] =
        [Event || #{~"event" := Event} <- events(Home)],
    ok = application:set_env(shikisha, flow_land_ms, 50),
    ok = shikisha:decide(Flow, approve),
    #{
        reason := no_checks,
        pr := ~"https://github.com/o/r/pull/1",
        sessions := Closed,
        files := [~"report-1.md", ~"diff-1.md", ~"review-1.md", ~"pr.md"]
    } = flow(Flow, at_gate),
    ?assertEqual(#{}, Closed),
    ?assertEqual(git(Tree, "rev-parse HEAD"), git(Origin, ["rev-parse ", Branch])),
    {ok, ~"a plan"} = file:read_file(filename:join(Home, "pr.md")),
    ok = shikisha:decide(Flow, {reject, ~"done"}),
    until(fun() -> shikisha:sessions() =:= [] end).

%% A task is a build without a reviewer: its author's report and diff go
%% to the gate, sending it back gives the author another round, and
%% approving ships it. A conductor proposes one with KIND: task.
flow_task(Config) ->
    Origin = git_repo(Config, "task-origin"),
    Clone = bin(filename:join(config(priv_dir, Config), "task-clone")),
    _ = sh(["git clone -q ", Origin, " ", Clone]),
    github(Clone, Origin),
    {error, invalid_agent} = shikisha:start_flow(#{
        kind => task, cwd => Clone, task => ~"x", author => ~"nobody"
    }),
    {ok, Flow} = shikisha:start_flow(#{kind => task, cwd => Clone, task => ~"add x"}),
    #{
        kind := task,
        round := 1,
        reason := ready,
        size := medium,
        home := Home,
        sessions := #{author := Author} = Sessions,
        files := [~"report-1.md", ~"diff-1.md"]
    } = flow(Flow, at_gate),
    ?assertEqual([author], maps:keys(Sessions)),
    ?assert(said(Author, ~"The operator reads the diff; there is no reviewer.")),
    [~"started", ~"step", ~"written", ~"diff", ~"gate"] =
        [Event || #{~"event" := Event} <- events(Home)],
    ok = shikisha:decide(Flow, {back, ~"also y"}),
    #{
        round := 2,
        reason := ready,
        files := [~"report-1.md", ~"diff-1.md", ~"report-2.md", ~"diff-2.md"]
    } =
        flow(Flow, at_gate),
    {error, not_a_plan} = shikisha:decide(Flow, {size, large}),
    ok = application:set_env(shikisha, flow_land_ms, 50),
    ok = shikisha:decide(Flow, approve),
    #{reason := no_checks, pr := ~"https://github.com/o/r/pull/1"} = flow(Flow, at_gate),
    {ok, ~"a plan\n\n---\n\na plan"} = file:read_file(filename:join(Home, "pr.md")),
    ok = shikisha:decide(Flow, {reject, ~"done"}),
    until(fun() -> shikisha:sessions() =:= [] end),
    ok = application:set_env(shikisha, conductor, #{agent => vibe, model => <<>>}),
    {ok, Id} = shikisha:start_flow(#{kind => conduct, cwd => Clone, task => ~"propose a task"}),
    #{proposal := #{kind := task}, sessions := #{author := Session}} = flow(Id, at_gate),
    ok = shikisha:decide(Id, approve),
    [#{id := Child}] = [Info || #{id := Other} = Info <- shikisha:flows(), Other > Id],
    #{kind := task, size := small, reason := ready, parent := Id} = flow(Child, at_gate),
    until(fun() -> said(Session, ~"(task) is at its gate: the author is done") end),
    ok = shikisha:decide(Child, {reject, ~"no"}),
    ok = shikisha:stop_session(Session),
    #{reason := closed} = flow(Id, done),
    %% A task an order of tasks covers starts as a build, and that order
    %% still covers it.
    ok = application:set_env(shikisha, orders, [
        #{
            name => ~"tasks",
            repos => [Clone],
            kinds => [task],
            sizes => [small],
            until => erlang:system_time(second) + 3600,
            protect => [],
            acts => [ship],
            veto => 900000,
            only => []
        }
    ]),
    {ok, Again} = shikisha:start_flow(#{kind => conduct, cwd => Clone, task => ~"propose a task"}),
    #{sessions := #{author := Second}} = flow(Again, at_gate),
    ok = shikisha:decide(Again, approve),
    [#{id := Promoted}] = [Info || #{id := Other} = Info <- shikisha:flows(), Other > Again],
    #{kind := build, reason := accepted, parent := Again, home := Home2} = flow(Promoted, at_gate),
    ?assertMatch(
        [#{~"reason" := ~"severity"}], [E || #{~"event" := ~"unordered"} = E <- events(Home2)]
    ),
    ok = shikisha:decide(Promoted, {reject, ~"no"}),
    ok = shikisha:stop_session(Second),
    #{reason := closed} = flow(Again, done),
    ok = application:unset_env(shikisha, orders),
    until(fun() -> shikisha:sessions() =:= [] end).

%% Approved work is pushed and its pull request opened by the flow, titled
%% by the report's PR line. Work that commits nothing never ships; a push
%% or a pull request that fails comes back to the gate, and approving again
%% tries again.
flow_ship(Config) ->
    Gh = bin(filename:join(config(priv_dir, Config), "ship-gh")),
    ok = filelib:ensure_path(Gh),
    true = os:putenv("FAKE_GH_DIR", binary_to_list(Gh)),
    ok = application:set_env(shikisha, flow_land_ms, 50),
    ok = file:write_file(
        filename:join(Gh, "view.json"), ~"{\"state\":\"OPEN\",\"mergeable\":\"MERGEABLE\"}"
    ),
    Origin = git_repo(Config, "ship-origin"),
    Clone = bin(filename:join(config(priv_dir, Config), "ship-clone")),
    _ = sh(["git clone -q ", Origin, " ", Clone]),
    github(Clone, Origin),
    {ok, Still} = shikisha:start_flow(#{kind => build, cwd => Clone, task => ~"change nothing"}),
    #{reason := no_changes, files := [~"report-1.md"], branch := Unused} = flow(Still, at_gate),
    ok = shikisha:decide(Still, approve),
    #{reason := no_changes} = flow(Still, done),
    ?assertMatch(
        <<"fatal", _/binary>>,
        git(Origin, ["rev-parse --verify --quiet ", Unused, " || echo fatal"])
    ),
    ok = file:write_file(filename:join(Gh, "create_fails"), ~""),
    {ok, Flow} = shikisha:start_flow(#{kind => task, cwd => Clone, task => ~"add x"}),
    _ = flow(Flow, at_gate),
    ok = shikisha:decide(Flow, approve),
    #{
        reason := push_failed,
        files := Files,
        home := Home
    } = flow(Flow, at_gate),
    ?assert(lists:member(~"push-1.md", Files)),
    {ok, ~"could not open the pull request\n"} = file:read_file(filename:join(Home, "push-1.md")),
    ok = file:delete(filename:join(Gh, "create_fails")),
    ok = shikisha:decide(Flow, approve),
    #{reason := no_checks, pr := ~"https://github.com/o/r/pull/1"} = flow(Flow, at_gate),
    {ok, Created} = file:read_file(filename:join(Gh, "created")),
    [_, Second] = binary:split(Created, ~"\n", [global, trim_all]),
    ?assertMatch(<<"pr create --repo=o/r --head=flow/", _/binary>>, Second),
    ?assertNotEqual(nomatch, binary:match(Second, ~" --title=feat: add x --body-file=")),
    ok = shikisha:decide(Flow, {reject, ~"done"}),
    until(fun() -> shikisha:sessions() =:= [] end).

%% A shipped pull request of github.com is watched with gh, with the flow's
%% sessions closed. A failed check goes to the gate with the checks in the
%% flow's files; sent back, a new author fixes it and the flow watches
%% again. Only `merge` merges, and only once the checks passed; a merge gh
%% refuses comes back to the gate. A pull request no check reports on is
%% taken as one without checks after a few looks.
flow_land(Config) ->
    Gh = bin(filename:join(config(priv_dir, Config), "gh")),
    ok = filelib:ensure_path(Gh),
    true = os:putenv("FAKE_GH_DIR", binary_to_list(Gh)),
    ok = application:set_env(shikisha, flow_land_ms, 50),
    Write = fun(Name, Text) -> ok = file:write_file(filename:join(Gh, Name), Text) end,
    Write("view.json", ~"{\"state\":\"OPEN\",\"mergeable\":\"MERGEABLE\"}"),
    Write("checks.json", ~"[{\"name\":\"ct\",\"bucket\":\"pending\",\"link\":\"\"}]"),
    Origin = git_repo(Config, "land-origin"),
    Clone = bin(filename:join(config(priv_dir, Config), "land-clone")),
    _ = sh(["git clone -q ", Origin, " ", Clone]),
    github(Clone, Origin),
    {ok, Flow} = shikisha:start_flow(#{kind => task, cwd => Clone, task => ~"land it"}),
    _ = flow(Flow, at_gate),
    ok = shikisha:decide(Flow, approve),
    #{
        pr := ~"https://github.com/o/r/pull/1",
        sessions := Closed,
        home := Home
    } =
        flow(Flow, landing),
    ?assertEqual(#{}, Closed),
    until(fun() -> shikisha:sessions() =:= [] end),
    Write(
        "checks.json",
        ~"[{\"name\":\"ct\",\"bucket\":\"fail\",\"link\":\"https://x/1\"},{\"name\":\"fmt\",\"bucket\":\"pass\"}]"
    ),
    #{reason := red, files := Files} = flow(Flow, at_gate),
    ?assert(lists:member(~"checks-1.md", Files)),
    {ok, ~"fail\tct\thttps://x/1\npass\tfmt\t\n"} =
        file:read_file(filename:join(Home, "checks-1.md")),
    {error, not_green} = shikisha:decide(Flow, merge),
    {error, use_merge} = shikisha:decide(Flow, approve),
    Write("checks.json", ~"[{\"name\":\"ct\",\"bucket\":\"pass\"}]"),
    ok = shikisha:decide(Flow, {back, ~"fix ct"}),
    until(fun() -> authoring(shikisha:flow(Flow)) end),
    #{sessions := #{author := Fixer}} = shikisha:flow(Flow),
    until(fun() -> said(Fixer, ~"and pushes the branch, and the pull request follows it") end),
    %% The fix comes to the gate with its diff, and is pushed on approve.
    #{round := 2, reason := ready, files := Fixed} = flow(Flow, at_gate),
    ?assert(lists:member(~"diff-2.md", Fixed)),
    ok = shikisha:decide(Flow, approve),
    #{round := 2, reason := green} = flow(Flow, at_gate),
    Write("merge_fails", ~""),
    ok = shikisha:decide(Flow, merge),
    #{reason := merge_failed, files := Failed} = flow(Flow, at_gate),
    ?assert(lists:member(~"merge-2.md", Failed)),
    ok = file:delete(filename:join(Gh, "merge_fails")),
    ok = shikisha:decide(Flow, merge),
    #{reason := merged} = flow(Flow, done),
    {ok, ~"pr merge https://github.com/o/r/pull/1 --squash --delete-branch\n"} =
        file:read_file(filename:join(Gh, "merged")),
    ok = file:delete(filename:join(Gh, "checks.json")),
    {ok, Quiet} = shikisha:start_flow(#{kind => task, cwd => Clone, task => ~"land it"}),
    _ = flow(Quiet, at_gate),
    ok = shikisha:decide(Quiet, approve),
    #{reason := no_checks} = flow(Quiet, at_gate),
    Write("view.json", ~"{\"state\":\"MERGED\",\"mergeable\":\"UNKNOWN\"}"),
    ok = shikisha:decide(Quiet, {back, ~"again"}),
    #{reason := ready} = flow(Quiet, at_gate),
    ok = shikisha:decide(Quiet, approve),
    #{reason := merged} = flow(Quiet, done),
    Write("checks_broken", ~""),
    {ok, Blind} = shikisha:start_flow(#{kind => task, cwd => Clone, task => ~"land it"}),
    _ = flow(Blind, at_gate),
    ok = shikisha:decide(Blind, approve),
    #{reason := unwatched} = flow(Blind, at_gate),
    {error, not_green} = shikisha:decide(Blind, merge),
    {error, use_merge} = shikisha:decide(Blind, approve),
    ok = file:delete(filename:join(Gh, "checks_broken")),
    ok = shikisha:decide(Blind, {reject, ~"by hand"}),
    until(fun() -> shikisha:sessions() =:= [] end).

%% Under a standing order of the config, an accepted build whose review owns
%% to nothing above medium, with the nonce of its prompt, and whose diff
%% touches no protected path is shipped without the operator, and merged,
%% at the commit it showed, once its checks pass and the veto window is
%% out. One the operator holds in the window waits for the operator's
%% merge. A high finding, a review with another nonce or a protected path
%% leaves the flow at its gate, and a flow the operator decided on is the
%% operator's from then. An order that only ships leaves the merge to the
%% operator, and the first order of the config that takes a change acts.
flow_ordered(Config) ->
    Gh = bin(filename:join(config(priv_dir, Config), "ordered-gh")),
    ok = filelib:ensure_path(Gh),
    true = os:putenv("FAKE_GH_DIR", binary_to_list(Gh)),
    ok = application:set_env(shikisha, flow_land_ms, 50),
    ok = application:set_env(shikisha, order_veto_ms, 300),
    Write = fun(Name, Text) -> ok = file:write_file(filename:join(Gh, Name), Text) end,
    Write("view.json", ~"{\"state\":\"OPEN\",\"mergeable\":\"MERGEABLE\"}"),
    Write("checks.json", ~"[{\"name\":\"ct\",\"bucket\":\"pass\"}]"),
    Origin = git_repo(Config, "ordered-origin"),
    Clone = bin(filename:join(config(priv_dir, Config), "ordered-clone")),
    _ = sh(["git clone -q ", Origin, " ", Clone]),
    github(Clone, Origin),
    Order = #{
        name => ~"own",
        repos => [Clone],
        kinds => [build],
        sizes => [small],
        until => erlang:system_time(second) + 3600,
        protect => [~"docs/"],
        acts => [merge, ship],
        veto => 900000,
        only => []
    },
    ok = application:set_env(shikisha, orders, [Order]),
    Build = fun(Task) ->
        {ok, F} = shikisha:start_flow(#{kind => build, size => small, cwd => Clone, task => Task}),
        F
    end,
    Merged = fun() ->
        case file:read_file(filename:join(Gh, "merged")) of
            {ok, Bin} -> length(binary:split(Bin, ~"\n", [global, trim_all]));
            {error, enoent} -> 0
        end
    end,
    Green = fun(Id) ->
        until(
            fun() ->
                case shikisha:flow(Id) of
                    #{reason := green} -> true;
                    _ -> false
                end
            end,
            1500
        ),
        shikisha:flow(Id)
    end,
    Shipped = Build(~"add x graded none"),
    #{reason := merged, order := {by, ~"own"}, home := Home, branch := Branch} =
        flow(Shipped, done),
    1 = Merged(),
    {ok,
        <<"pr merge https://github.com/o/r/pull/1 --squash --delete-branch --match-head-commit ",
            Head:40/binary, "\n">>} = file:read_file(filename:join(Gh, "merged")),
    ?assertEqual(Head, git(Origin, ["rev-parse ", Branch])),
    Decided = [
        {maps:get(~"decision", E), maps:get(~"order", E, none)}
     || #{~"event" := ~"decision"} = E <- events(Home)
    ],
    ?assertEqual([{~"approved", ~"own"}, {~"merge", ~"own"}], Decided),
    ?assertMatch([#{~"act" := ~"merge", ~"order" := ~"own"}], [
        E
     || #{~"event" := ~"ordered"} = E <- events(Home)
    ]),

    ok = application:set_env(shikisha, order_veto_ms, 1000),
    Held = Build(~"add y graded none"),
    #{order := {merging, ~"own", _}} = Green(Held),
    ok = shikisha:decide(Held, hold),
    #{order := held} = shikisha:flow(Held),
    timer:sleep(1500),
    #{state := at_gate, reason := green} = shikisha:flow(Held),
    1 = Merged(),
    ok = shikisha:decide(Held, merge),
    #{reason := merged} = flow(Held, done),
    2 = Merged(),

    ok = application:set_env(shikisha, order_veto_ms, 300),
    High = Build(~"add z graded high"),
    #{reason := accepted, order := none, home := HighHome} = flow(High, at_gate),
    ?assertMatch(
        [#{~"reason" := ~"severity"}], [E || #{~"event" := ~"unordered"} = E <- events(HighHome)]
    ),
    ok = shikisha:decide(High, approve),
    #{order := held} = Green(High),
    timer:sleep(600),
    #{state := at_gate, reason := green} = shikisha:flow(High),
    2 = Merged(),
    ok = shikisha:decide(High, {reject, ~"done"}),

    Forged = Build(~"add u graded forged"),
    #{reason := accepted, order := none, home := ForgedHome} = flow(Forged, at_gate),
    ?assertMatch(
        [#{~"reason" := ~"severity"}], [E || #{~"event" := ~"unordered"} = E <- events(ForgedHome)]
    ),
    ok = shikisha:decide(Forged, {reject, ~"done"}),

    Guarded = Build(~"add w graded none touch docs"),
    #{reason := accepted, order := none, home := GuardedHome} = flow(Guarded, at_gate),
    ?assertMatch(
        [#{~"reason" := ~"protected"}],
        [E || #{~"event" := ~"unordered"} = E <- events(GuardedHome)]
    ),
    ok = shikisha:decide(Guarded, {reject, ~"done"}),

    %% Tiers: an order that only ships leaves the merge to the operator; one
    %% kept to docs/ takes a change inside it before a broader order does.
    Docs = Order#{name := ~"docs", protect := [], only := [~"docs/"]},
    Ships = Order#{name := ~"ships", acts := [ship]},
    ok = application:set_env(shikisha, orders, [Docs, Ships]),
    Shipped2 = Build(~"add t graded none"),
    #{order := {by, ~"ships"}} = Green(Shipped2),
    timer:sleep(600),
    #{state := at_gate, reason := green, order := {by, ~"ships"}} = shikisha:flow(Shipped2),
    2 = Merged(),
    ok = shikisha:decide(Shipped2, {reject, ~"done"}),
    Documented = Build(~"add s graded none touch docs"),
    #{reason := merged, order := {by, ~"docs"}} = flow(Documented, done),
    3 = Merged(),

    ok = application:set_env(shikisha, orders, [Order#{until := erlang:system_time(second)}]),
    Late = Build(~"add v graded none"),
    #{reason := accepted, order := none} = flow(Late, at_gate),
    ok = shikisha:decide(Late, {reject, ~"done"}),
    until(fun() -> shikisha:sessions() =:= [] end).

%% A plan reads the default branch as a fetch finds it, not the branch the
%% checkout is on, which it leaves as it was. A build of it on a default
%% branch that moved since is told so.
flow_plan_fresh(Config) ->
    Origin = git_repo(Config, "fresh-origin"),
    Clone = bin(filename:join(config(priv_dir, Config), "fresh-clone")),
    _ = sh(["git clone -q ", Origin, " ", Clone]),
    github(Clone, Origin),
    Newest = commit(Origin, "main", "newer"),
    _ = commit(Clone, "feature", "mine"),
    {ok, Plan} = shikisha:start_flow(#{cwd => Clone, task => ~"add x"}),
    #{
        cwd := Read,
        home := Home
    } = flow(Plan, at_gate),
    <<Prefix:(byte_size(Clone))/binary, "-plan-", _/binary>> = Read,
    ?assertEqual(Clone, Prefix),
    ?assertEqual(Newest, git(Read, "rev-parse HEAD")),
    ?assertEqual(~"feature", git(Clone, "rev-parse --abbrev-ref HEAD")),
    [#{~"base" := Newest} | _] = events(Home),
    _ = commit(Origin, "main", "later"),
    ok = shikisha:decide(Plan, approve),
    _ = flow(Plan, done),
    {ok, Build} = shikisha:start_flow(#{kind => build, plan => Plan}),
    until(fun() -> authoring(shikisha:flow(Build)) end),
    #{sessions := #{author := Author}} = shikisha:flow(Build),
    until(fun() ->
        said(Author, ~"The default branch has 1 commits that the plan was not written against")
    end),
    _ = flow(Build, at_gate),
    ok = shikisha:decide(Build, {reject, ~"done"}),
    until(fun() -> shikisha:sessions() =:= [] end).

commit(Repo, Branch, Text) ->
    _ = sh(["git -C ", Repo, " checkout -q -B ", Branch]),
    ok = file:write_file(filename:join(Repo, "README"), Text),
    _ = sh(["git -C ", Repo, " add README"]),
    _ = sh(["git -C ", Repo, " -c user.name=t -c user.email=t@example.invalid commit -q -m c"]),
    git(Repo, "rev-parse HEAD").

%% A build of an approved plan flow gets its last plan.
flow_build_plan(Config) ->
    Repo = git_repo(Config, "planned"),
    {ok, Plan} = shikisha:start_flow(#{cwd => Repo, task => ~"add x"}),
    _ = flow(Plan, at_gate),
    {error, not_approved} = shikisha:start_flow(#{kind => build, plan => Plan}),
    ok = shikisha:decide(Plan, approve),
    _ = flow(Plan, done),
    {ok, Flow} = shikisha:start_flow(#{kind => build, plan => Plan, task => ~"ignored"}),
    #{
        reason := accepted,
        home := Home,
        cwd := Tree
    } = flow(Flow, at_gate),
    {ok, ~"a plan\n"} = file:read_file(filename:join(Home, "plan.md")),
    {ok, ~"a plan\n"} = shikisha:flow_file(Flow, ~"plan.md"),
    ?assertNotEqual(Repo, Tree),
    ok = shikisha:decide(Flow, {reject, ~"not now"}),
    _ = flow(Flow, rejected),
    until(fun() -> shikisha:sessions() =:= [] end).

%% One step approves a plan at its gate and starts its build. A build at its
%% gate is never built this way: approving it ships. A parent from outside
%% a conductor is dropped.
flow_approve_build(Config) ->
    Repo = git_repo(Config, "approve-build"),
    {ok, Plan} = shikisha:start_flow(#{cwd => Repo, task => ~"add x", parent => 5}),
    {error, not_at_gate} = shikisha:build(Plan),
    _ = flow(Plan, at_gate),
    {ok, Build} = shikisha:build(Plan),
    #{reason := approved} = flow(Plan, done),
    #{
        kind := build,
        reason := accepted,
        home := Home,
        parent := none
    } = flow(Build, at_gate),
    {ok, ~"a plan\n"} = file:read_file(filename:join(Home, "plan.md")),
    {error, not_a_plan} = shikisha:build(Build),
    #{state := at_gate} = shikisha:flow(Build),
    {error, not_at_gate} = shikisha:build(Plan),
    {error, no_flow} = shikisha:build(Build + 1000),
    ok = shikisha:decide(Build, {reject, ~"not now"}),
    _ = flow(Build, rejected),
    until(fun() -> shikisha:sessions() =:= [] end).

%% A plan names its size, the reviewer may size it again, the operator sets
%% it at the gate, and the build runs the models the config pairs with it.
flow_sizes(Config) ->
    Repo = git_repo(Config, "sizes"),
    Role = fun(Agent, Model) -> #{agent => Agent, model => Model} end,
    ok = application:set_env(shikisha, models, #{
        opencode => [~"fake-small", ~"fake-large"], vibe => [~"fake-default"]
    }),
    ok = application:set_env(shikisha, flow_pairs, #{
        small => #{
            author => Role(opencode, ~"fake-small"), reviewer => Role(vibe, ~"fake-default")
        },
        large => #{author => Role(opencode, ~"fake-large"), reviewer => Role(vibe, <<>>)}
    }),
    {ok, Plan} = shikisha:start_flow(#{cwd => Repo, task => ~"add x, sized small"}),
    #{size := small, builds := #{author := #{model := ~"fake-small"}}} = flow(Plan, at_gate),
    {ok, Resized} = shikisha:start_flow(#{cwd => Repo, task => ~"add y, sized small, resize large"}),
    #{size := large, builds := #{author := #{model := ~"fake-large"}}} = flow(Resized, at_gate),
    ok = shikisha:decide(Resized, {reject, ~"done"}),
    ok = shikisha:decide(Plan, {size, large}),
    #{size := large} = shikisha:flow(Plan),
    {error, invalid_size} = sized(Plan, huge),
    ok = shikisha:decide(Plan, {size, small}),
    {ok, Build} = shikisha:build(Plan),
    #{kind := build, size := small, models := #{author := ~"fake-small"}} = shikisha:flow(Build),
    until(fun() -> authoring(shikisha:flow(Build)) end),
    #{sessions := #{author := Author}} = shikisha:flow(Build),
    until(fun() -> modelled(shikisha:info(Author)) =:= ~"fake-small" end),
    _ = flow(Build, at_gate),
    {error, not_a_plan} = shikisha:decide(Build, {size, large}),
    ok = shikisha:decide(Build, {reject, ~"not now"}),
    _ = flow(Build, rejected),
    {error, invalid_size} = shikisha:start_flow(#{
        kind => build, cwd => Repo, task => ~"x", size => huge
    }),
    {error, invalid_model} = shikisha:start_flow(#{
        cwd => Repo, task => ~"x", author => ~"opencode:fake-huge"
    }),
    until(fun() -> shikisha:sessions() =:= [] end).

sized(Flow, Size) ->
    shikisha:decide(Flow, {size, Size}).

%% A step whose prompt was dropped before it ran is given once more, on the
%% model picked, and the flow goes on; it does not wait for a turn that
%% never comes.
flow_dropped(Config) ->
    Repo = git_repo(Config, "dropped"),
    ok = application:set_env(shikisha, models, #{opencode => [~"fake-late"]}),
    {ok, Id} = shikisha:start_flow(#{
        cwd => Repo, task => ~"add x", author => ~"opencode:fake-late"
    }),
    #{sessions := #{author := Author}} = flow(Id, at_gate),
    #{model := ~"fake-late", turns := 1} = info(Author),
    ?assert(said(Author, ~"model not found yet")),
    ok = shikisha:decide(Id, {reject, ~"done"}),
    until(fun() -> shikisha:sessions() =:= [] end).

%% A conductor talks in its own session and proposes; a proposal it cannot
%% read is sent back to it. The operator starts what the gate showed and
%% nothing written since, and the conductor hears how the flow it started
%% goes. That flow, and a build of it, name the conductor as their parent.
%% Closing its session ends it.
flow_conduct(Config) ->
    Repo = git_repo(Config, "conduct"),
    ok = application:set_env(shikisha, conductor, #{agent => vibe, model => <<>>}),
    {ok, Id} = shikisha:start_flow(#{kind => conduct, cwd => Repo, task => ~"propose junk"}),
    #{
        kind := conduct,
        reason := proposed,
        size := small,
        proposal := #{kind := build, size := small, title := ~"add x"},
        builds := #{author := #{agent := opencode}, reviewer := #{agent := vibe}},
        files := [~"proposal.md"],
        sessions := #{author := Session},
        dir := Dir
    } = flow(Id, at_gate),
    #{title := Title, agent := vibe} = info(Session),
    ?assert(said(Session, ~"The checkout is on branch main")),
    ?assertEqual(<<"conductor of flow ", (integer_to_binary(Id))/binary>>, Title),
    until(fun() -> said(Session, ~"shikisha: the proposal could not be read: KIND") end),
    ok = sized(Id, large),
    #{size := large, proposal := #{size := large}} = shikisha:flow(Id),
    {error, invalid_size} = sized(Id, huge),
    {error, not_a_plan} = shikisha:build(Id),
    ok = file:write_file(
        filename:join(Dir, "proposal.md"), ~"KIND: plan\nSIZE: medium\nTITLE: redo y\n\nspec\n"
    ),
    {error, proposal_changed} = shikisha:decide(Id, approve),
    #{state := at_gate, proposal := #{kind := plan, title := ~"redo y"}} = shikisha:flow(Id),
    ok = shikisha:decide(Id, approve),
    #{state := talking, parent := none} = shikisha:flow(Id),
    [#{id := Child, kind := plan, parent := Id}] = [
        Flow
     || #{id := Other} = Flow <- shikisha:flows(), Other > Id
    ],
    until(fun() ->
        said(Session, <<"shikisha: the operator started flow ", (integer_to_binary(Child))/binary>>)
    end),
    #{sessions := #{author := Planner}} = flow(Child, at_gate),
    ?assert(said(Planner, ~"redo y")),
    until(fun() ->
        said(
            Session,
            <<"shikisha: flow ", (integer_to_binary(Child))/binary, " (plan) is at its gate">>
        )
    end),
    {ok, Built} = shikisha:build(Child),
    #{kind := build, parent := Id} = flow(Built, at_gate),
    until(fun() -> said(Session, ~"(plan) was approved") end),
    ok = shikisha:decide(Built, {reject, ~"not now"}),
    ok = shikisha:stop_session(Session),
    #{reason := closed} = flow(Id, done),
    until(fun() -> shikisha:sessions() =:= [] end).

%% A conductor in a directory that is in no repository names the
%% repository of each proposal, and one that does not is sent back. A flow
%% it proposed starts there; when it fails the conductor is told why, and
%% the proposal comes back to the gate after the conductor's next turn.
flow_conduct_repo(_Config) ->
    Space = outside(),
    App = init_repo(filename:join(Space, "app")),
    _ = sh(["git -C ", App, " remote add origin ", filename:join(Space, "gone")]),
    ok = application:set_env(shikisha, conductor, #{agent => vibe, model => <<>>}),
    {ok, Lost} = shikisha:start_flow(#{kind => conduct, cwd => Space, task => ~"propose"}),
    #{sessions := #{author := Wanders}} = flow(Lost, talking),
    until(fun() -> said(Wanders, ~"not in a git repository, and a proposal made here") end),
    ?assert(said(Wanders, ~"The directory you run in is not in a git repository")),
    #{state := talking, proposal := none} = shikisha:flow(Lost),
    ok = shikisha:stop_session(Wanders),
    #{reason := closed} = flow(Lost, done),
    {ok, Id} = shikisha:start_flow(#{kind => conduct, cwd => Space, task => ~"propose in app"}),
    #{proposal := #{repo := App}, sessions := #{author := Session}} = flow(Id, at_gate),
    ok = shikisha:decide(Id, approve),
    [#{id := Child, parent := Id}] = [
        Flow
     || #{id := Other} = Flow <- shikisha:flows(), Other > Id
    ],
    #{cwd := App, reason := fetch_failed} = flow(Child, failed),
    until(fun() ->
        said(
            Session,
            <<"the operator started flow ", (integer_to_binary(Child))/binary, ", a build in ",
                App/binary>>
        )
    end),
    until(fun() -> said(Session, ~"failed: git fetch origin failed in its repository") end),
    #{reason := proposed, proposal := #{repo := App}} = flow(Id, at_gate),
    ok = shikisha:decide(Id, {reject, ~"later"}),
    ok = shikisha:stop_session(Session),
    #{reason := closed} = flow(Id, done),
    until(fun() -> shikisha:sessions() =:= [] end),
    ok = file:del_dir_r(Space).

%% A new directory in no repository: the suite's priv_dir is in the
%% checkout it runs from. The name holds the time, since a failed run
%% leaves its directory and unique integers start over in each node.
outside() ->
    Name = io_lib:format("~b-~b", [os:system_time(), erlang:unique_integer([positive])]),
    Dir = bin(filename:join(filename:basedir(user_cache, "shikisha-tests"), Name)),
    ok = filelib:ensure_path(Dir),
    {ok, []} = file:list_dir(Dir),
    Dir.

authoring(#{sessions := #{author := _}}) -> true;
authoring(_Info) -> false.

modelled(#{model := Model}) -> Model;
modelled(_Info) -> none.

flow_build_refused(_Config) ->
    {error, no_flow} = shikisha:start_flow(#{kind => build, plan => 999}),
    {error, invalid_text} = shikisha:start_flow(#{kind => build, from => 1}),
    {error, {not_a_directory, _}} = shikisha:start_flow(#{
        kind => build, cwd => ~"/no/such/dir", task => ~"x"
    }),
    NoRepo = outside(),
    {ok, Flow} = shikisha:start_flow(#{kind => build, cwd => NoRepo, task => ~"x"}),
    #{reason := not_a_repo} = flow(Flow, failed),
    ok = file:del_dir(NoRepo),
    [] = shikisha:sessions().

git_repo(Config, Name) ->
    init_repo(filename:join(config(priv_dir, Config), Name)).

%% A clone whose origin reads as a repository of github.com, as gh is told
%% it by name, while git reaches the local one.
github(Clone, Origin) ->
    Url = "https://github.com/o/r",
    _ = sh(["git -C ", Clone, " remote set-url origin ", Url]),
    _ = sh(["git -C ", Clone, " config url.", Origin, ".insteadOf ", Url]),
    ok.

init_repo(Repo) ->
    ok = filelib:ensure_path(Repo),
    ok = file:write_file(filename:join(Repo, "README"), ~"x\n"),
    _ = sh(["git -C ", Repo, " init -q -b main"]),
    _ = sh(["git -C ", Repo, " add README"]),
    _ = sh([
        "git -C ", Repo, " -c user.name=t -c user.email=t@example.invalid commit -q -m init"
    ]),
    bin(Repo).

git(Dir, Args) ->
    string:trim(bin(sh(["git -C ", Dir, " ", Args]))).

sh(Command) ->
    case unicode:characters_to_list(Command) of
        Chars when is_list(Chars) -> os:cmd(Chars)
    end.

bin(Chars) ->
    case unicode:characters_to_binary(Chars) of
        Bin when is_binary(Bin) -> Bin
    end.

%% A real repository: a plan reads a worktree of it, and a directory with a
%% `.git` that is not one would have git find the checkout the suite runs
%% from.
repo(Config, Name) ->
    Repo = git_repo(Config, Name),
    ok = file:write_file(filename:join([Repo, ".git", "info", "exclude"]), ~"# kept"),
    Repo.

flow(Id, Wanted) ->
    until(fun() -> state_of(shikisha:flow(Id)) =:= Wanted end, 1500),
    shikisha:flow(Id).

state_of(#{state := State}) -> State;
state_of({error, Reason}) -> Reason.

events(Dir) ->
    {ok, Bin} = file:read_file(filename:join(Dir, "events.jsonl")),
    [json:decode(Line) || Line <- binary:split(Bin, ~"\n", [global, trim_all])].

log(Id) ->
    shikisha:log(Id).

start(Opts) ->
    shikisha:start_session(Opts).

switch(Id, Mode) ->
    shikisha:mode(Id, Mode).

config(Key, Config) ->
    proplists:get_value(Key, Config).

gone(Id) ->
    receive
        {shikisha, Id, gone} -> ok;
        {shikisha, Id, changed} -> gone(Id)
    after 5000 -> ct:fail(not_gone)
    end.

asked(Id) ->
    #{pending := [#{id := Request} | _]} = state(Id, awaiting_permission),
    Request.

state(Id, Wanted) ->
    until(fun() -> maps:get(state, info(Id)) =:= Wanted end),
    info(Id).

%% Not /proc, which macOS does not have.
alive(OsPid) ->
    os:cmd("kill -0 " ++ integer_to_list(OsPid) ++ " 2>/dev/null && echo alive") =/= [].

until(Check) ->
    until(Check, 250).

until(Check, Tries) ->
    try Check() of
        true -> ok;
        false -> again(Check, Tries)
    catch
        _:_ -> again(Check, Tries)
    end.

again(_Check, 0) ->
    ct:fail(timed_out);
again(Check, Tries) ->
    timer:sleep(20),
    until(Check, Tries - 1).
