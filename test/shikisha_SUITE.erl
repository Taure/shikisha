-module(shikisha_SUITE).

-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1, init_per_testcase/2, end_per_testcase/2]).
-export([
    echo/1,
    markdown/1,
    idle_start/1,
    allow/1,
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
    watch/1,
    fleet_restart/1,
    driven/1,
    driven_interrupt/1
]).

all() ->
    [
        echo,
        markdown,
        idle_start,
        allow,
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
        watch,
        fleet_restart,
        driven,
        driven_interrupt
    ].

init_per_suite(Config) ->
    Fake = filename:join(config(data_dir, Config), "fake_claude"),
    ok = application:load(shikisha),
    ok = application:set_env(shikisha, claude_cmd, ["escript", Fake]),
    ok = application:set_env(shikisha, min_free_mb, 0),
    {ok, _} = application:ensure_all_started(shikisha),
    Config.

end_per_suite(_Config) ->
    application:stop(shikisha).

init_per_testcase(_Case, Config) ->
    ok = application:set_env(shikisha, max_sessions, 4),
    Config.

end_per_testcase(_Case, _Config) ->
    _ = [shikisha:stop_session(Id) || #{id := Id} <- shikisha:sessions()],
    until(fun() -> shikisha:sessions() =:= [] end).

echo(_Config) ->
    {ok, Id} = shikisha:start_session(#{prompt => ~"hi"}),
    #{turns := 1, title := ~"hi", session_id := ~"fake-1", model := ~"fake"} = state(Id, idle),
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
            ~"⏺ Bash touch x",
            ~"? permission: Bash touch x",
            ~"  ⎿ allowed",
            ~"  ⎿ ok",
            ~"allowed",
            ~"✓ done"
        ],
        log(Id)
    ).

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
    [~"> big", Big, ~"✓ done"] = log(Id),
    ?assertEqual(200000, byte_size(Big)).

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
    #{pending := [#{id := ~"req-a"}, #{id := ~"req-b"}]} = state(Id, awaiting_permission),
    ok = shikisha:interrupt(Id),
    until(fun() -> not lists:member(~"req-a", [Request || #{id := Request} <- pending(Id)]) end),
    ?assertEqual({error, another_request}, shikisha:allow(Id, ~"req-a")).

%% Swaps the driver of a running session for the one of the tests.
counting(Id) ->
    {ok, Pid} = shikisha_fleet:pid(Id),
    _ = sys:replace_state(Pid, fun({State, #{} = Data}) ->
        {State, Data#{driver := shikisha_counting_driver, dstate := 0}}
    end),
    Pid.

pending(Id) ->
    maps:get(pending, info(Id)).

%% Without specs these come back untyped, which is what a test wants: it
%% matches on the one shape it expects, or passes a value the spec forbids.
info(Id) ->
    shikisha:info(Id).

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
