-module(shikisha_daemon_SUITE).

-include_lib("stdlib/include/assert.hrl").
-include_lib("kernel/include/file.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1, init_per_testcase/2, end_per_testcase/2]).
-export([
    attach/1,
    numbered/1,
    weighed/1,
    detailed/1,
    details/1,
    events/1,
    detach_keeps_sessions/1,
    two_consoles/1,
    mode/1,
    private_socket/1,
    idle_exit/1,
    never_attached/1,
    stop_keeps/1,
    titled/1,
    waits/1,
    stop_forgets/1,
    restart_agent/1,
    restart/1,
    flow_restart/1,
    flow_restart_spent/1,
    flow_restart_fresh_cost/1,
    flow_resume_step/1,
    flow_restart_waiting/1,
    forgotten/1,
    fleet_restart/1,
    not_restored/1,
    damaged_file/1,
    orphans/1,
    gone_directory/1,
    newer_file/1,
    old_stop/1,
    keep_from_stranger/1,
    batched/1,
    stop_keeps_latest/1,
    start_ignores_saved_fields/1,
    args_not_saved/1,
    version/1,
    bad_requests/1,
    answers/1,
    commands/1,
    shell/1,
    shell_locale/1,
    shell_flow/1,
    shell_stranger/1,
    stale_socket/1,
    not_a_socket/1,
    shared_directory/1,
    daemon/1,
    limits/1,
    reload/1,
    reload_daemon/1,
    reload_slow/1,
    reload_carries/1,
    detach/1,
    wait_limit/1,
    conductor_tools/1,
    conductor_boundary/1
]).

all() ->
    [
        attach,
        numbered,
        weighed,
        detailed,
        details,
        events,
        detach_keeps_sessions,
        two_consoles,
        mode,
        private_socket,
        idle_exit,
        never_attached,
        stop_keeps,
        titled,
        waits,
        stop_forgets,
        restart_agent,
        restart,
        flow_restart,
        flow_restart_spent,
        flow_restart_fresh_cost,
        flow_resume_step,
        flow_restart_waiting,
        forgotten,
        fleet_restart,
        not_restored,
        damaged_file,
        orphans,
        gone_directory,
        newer_file,
        old_stop,
        keep_from_stranger,
        batched,
        stop_keeps_latest,
        start_ignores_saved_fields,
        args_not_saved,
        version,
        bad_requests,
        answers,
        commands,
        shell,
        shell_locale,
        shell_flow,
        shell_stranger,
        stale_socket,
        not_a_socket,
        shared_directory,
        daemon,
        limits,
        reload,
        reload_daemon,
        reload_slow,
        reload_carries,
        detach,
        wait_limit,
        conductor_tools,
        conductor_boundary
    ].

init_per_suite(Config) ->
    _ = application:load(shikisha),
    ok = application:set_env(
        shikisha,
        data_dir,
        unicode:characters_to_binary(filename:join(config(priv_dir, Config), "state"))
    ),
    Tests = filename:dirname(filename:dirname(config(data_dir, Config))),
    Fake = filename:join([Tests, "shikisha_SUITE_data", "fake_claude"]),
    ok = application:set_env(shikisha, claude_cmd, ["escript", Fake]),
    Acp = filename:join([Tests, "shikisha_SUITE_data", "fake_acp"]),
    ok = application:set_env(shikisha, opencode_cmd, ["escript", Acp, "--resume"]),
    ok = application:set_env(shikisha, vibe_cmd, ["escript", Acp, "--load"]),
    ok = application:set_env(shikisha, min_free_mb, 0),
    [{fake, Fake} | Config].

end_per_suite(_Config) ->
    application:unload(shikisha).

init_per_testcase(_Case, Config) ->
    Dir = temp_dir(),
    Path = filename:join([Dir, "run", "sock"]),
    %% The suite starts the application with `ensure_all_started/1`, not
    %% `main(["daemon"])`, so this only pins the file the suite's own
    %% `shikisha_config:load()` calls read when they do not set one.
    true = os:putenv(
        "SHIKISHA_CONFIG", lists:flatten(io_lib:format("~ts/config.json", [Dir]))
    ),
    ok = application:set_env(shikisha, socket, Path),
    {ok, _} = application:ensure_all_started(shikisha),
    [{dir, Dir}, {socket, Path} | Config].

end_per_testcase(_Case, Config) ->
    _ = application:stop(shikisha),
    ok = application:unset_env(shikisha, max_sessions),
    ok = application:unset_env(shikisha, socket),
    ok = application:unset_env(shikisha, escript),
    ok = application:unset_env(shikisha, mcp),
    _ = [
        application:unset_env(shikisha, Key)
     || Key <- [
            mcp_servers,
            sandbox,
            orders,
            notify,
            models,
            model_families,
            flow_pairs,
            conductor
        ]
    ],
    true = os:unsetenv("SHIKISHA_CONFIG"),
    file:del_dir_r(config(dir, Config)).

attach(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    ?assertEqual([], call(Client, sessions)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    #{title := ~"hi", turns := 1} = state(Client, Id, idle),
    ?assertEqual(
        [
            [{[bold, cyan], ~"> "}, {[bold], ~"hi"}],
            [{[], ~"echo: hi"}],
            [{[green], ~"✓ done"}]
        ],
        call(Client, {log, Id})
    ),
    %% A console asks for the lines after the ones it has, and gets all of
    %% them when it asks for more than the session wrote.
    Done = [{[green], ~"✓ done"}],
    ?assertMatch(#{first := 0, from := 0, lines := [_, _, Done]}, call(Client, {log, Id, 0})),
    ?assertEqual(#{first => 0, from => 2, lines => [Done]}, call(Client, {log, Id, 2})),
    ?assertEqual(#{first => 0, from => 3, lines => []}, call(Client, {log, Id, 3})),
    ?assertMatch(#{first := 0, from := 0, lines := [_, _, Done]}, call(Client, {log, Id, 4})),
    #{sessions := [#{id := Id, since := Since}], now := Now, free_mb := Free} =
        call(Client, status),
    ?assert(Now >= Since),
    ?assert(Free =:= undefined orelse is_integer(Free)),
    ok = call(Client, {send, Id, ~"again"}),
    until(fun() -> maps:get(turns, info(Client, Id)) =:= 2 end),
    ok = call(Client, {close, Id}),
    until(fun() -> call(Client, sessions) =:= [] end),
    ?assertEqual({error, not_found}, call(Client, {log, Id})).

%% A line keeps its number when the session drops older lines, so a console
%% reading the log is not moved by what is dropped.
numbered(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"flood"}}),
    _ = state(Client, Id, idle),
    #{first := 15001, from := 15001, lines := Lines} = call(Client, {log, Id, 0}),
    ?assertEqual(10001, length(Lines)),
    ?assertEqual({said, [{[], ~"25000"}]}, lists:nth(10000, Lines)),
    ?assertEqual(
        #{first => 15001, from => 25001, lines => [[{[green], ~"✓ done"}]]},
        call(Client, {log, Id, 25001})
    ),
    %% A restart keeps the numbers: the next daemon reads on from the same line.
    until(fun() ->
        element(1, shikisha_history:load(shikisha_history:path(path(Config), Id))) =:= 15001
    end),
    ok = restart(),
    {ok, Again} = shikisha_client:attach(path(Config)),
    #{first := 15001, from := 25001, lines := [[{[green], ~"✓ done"}], [{[yellow], _}]]} =
        call(Again, {log, Id, 25001}),
    ok = call(Again, {close, Id}).

%% What tools gave back does not count against the lines a log keeps: they
%% are counted as they show with the details hidden.
detailed(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"chatty"}}),
    _ = state(Client, Id, idle),
    #{first := 0, lines := Lines} = call(Client, {log, Id, 0}),
    ?assert(length(Lines) > 20000),
    ok = call(Client, {close, Id}).

%% Long lines are dropped by their weight as well as by their number.
weighed(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"heavy"}}),
    _ = state(Client, Id, idle),
    #{first := First, lines := Lines} = call(Client, {log, Id, 0}),
    ?assert(First > 1000),
    Texts = [Text || Entry <- Lines, {_, Text} <- line(Entry)],
    ?assert(length(Texts) > 1000),
    ?assert(lists:sum([byte_size(Text) || Text <- Texts]) =< 8 bsl 20),
    ?assertEqual([{[green], ~"✓ done"}], lists:last(Lines)),
    ?assertEqual([{said, [{[], ~"light"}]}], [Line || {said, [{[], ~"light"}]} = Line <- Lines]),
    ok = call(Client, {close, Id}).

%% What a tool gave back is sent to a console as detail, and left out of the
%% log as it is shown at first. A prompt is marked as one, and so is what
%% the agent says; a script reads neither mark.
details(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"tools"}}),
    _ = state(Client, Id, idle),
    Shown = [
        [{[bold, cyan], ~"> "}, {[bold], ~"tools"}],
        [{[tan], ~"▸ "}, {[bold, tan], ~"Bash"}, {[dim], ~"  ls"}],
        [{[dim], <<"  ⎿ a.erl…"/utf8>>}],
        [{[], ~"three files"}],
        [{[green], ~"✓ done"}]
    ],
    ?assertEqual(Shown, call(Client, {log, Id})),
    [Prompt, Call, Summary, Said, Done] = Shown,
    ?assertEqual(
        #{
            first => 0,
            from => 0,
            lines => [
                {prompt, Prompt},
                Call,
                Summary,
                {detail, [{[dim], ~"    a.erl"}]},
                {detail, [{[dim], ~"    b.erl"}]},
                {detail, [{[dim], ~"    c.erl"}]},
                {said, Said},
                Done
            ]
        },
        call(Client, {log, Id, 0})
    ),
    ok = call(Client, {close, Id}).

line({_Kind, Line}) -> Line;
line(Line) -> Line.

events(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    ok = shikisha_client:watch(Client),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    ok = event(Id, changed),
    _ = state(Client, Id, idle),
    ok = call(Client, {close, Id}),
    ok = event(Id, gone).

detach_keeps_sessions(Config) ->
    {ok, First} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(First, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    #{os_pid := OsPid} = state(First, Id, working),
    ok = shikisha_client:close(First),
    {ok, Second} = shikisha_client:attach(path(Config)),
    #{state := working, os_pid := OsPid} = info(Second, Id),
    ?assert(alive(OsPid)),
    ok = call(Second, {interrupt, Id}),
    _ = state(Second, Id, idle),
    [[{[bold, cyan], ~"> "}, {[bold], ~"slow"}] | _] = call(Second, {log, Id}).

two_consoles(Config) ->
    {ok, One} = shikisha_client:attach(path(Config)),
    {ok, Two} = shikisha_client:attach(path(Config)),
    Watcher = self(),
    Other = spawn_link(fun() ->
        ok = shikisha_client:watch(Two),
        Watcher ! watching,
        receive
            {shikisha, Id, changed} -> Watcher ! {seen, Id}
        end
    end),
    receive
        watching -> ok
    end,
    {ok, Id} = call(One, {start, #{cwd => dir(Config), prompt => ~"perm"}}),
    receive
        {seen, Id} -> ok
    after 5000 -> ct:fail({no_event, Other})
    end,
    #{pending := [#{id := Request, tool := ~"Bash"}]} = state(Two, Id, awaiting_permission),
    ok = call(Two, {allow, Id, Request}),
    #{pending := []} = state(One, Id, idle).

mode(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(
        Client, {start, #{cwd => dir(Config), prompt => ~"perm", mode => ~"plan"}}
    ),
    #{mode := ~"plan"} = state(Client, Id, awaiting_permission),
    ok = call(Client, {mode, Id, ~"auto"}),
    until(fun() -> maps:get(mode, info(Client, Id)) =:= ~"auto" end),
    ?assertEqual({error, invalid_mode}, call(Client, {mode, Id, ~"dontAsk"})),
    ?assertEqual(
        {error, invalid_mode},
        call(Client, {start, #{cwd => dir(Config), mode => ~"bypassPermissions"}})
    ),
    #{pending := [#{id := Request}]} = info(Client, Id),
    ok = call(Client, {deny, Id, Request, ~"not like this"}),
    #{mode := ~"auto"} = state(Client, Id, idle),
    Log = [
        iolist_to_binary([Text || {_, Text} <- Line])
     || Line <- call(Client, {log, Id})
    ],
    ?assert(lists:member(~"denied: not like this", Log)),
    ?assert(lists:member(~"· mode auto", Log)).

private_socket(Config) ->
    Path = path(Config),
    ?assertEqual(8#600, access(Path)),
    ?assertEqual(8#700, access(filename:dirname(Path))).

idle_exit(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config)}}),
    ok = call(Client, {close, Id}),
    until(fun() -> call(Client, sessions) =:= [] end),
    ok = shikisha_client:close(Client),
    ok = shikisha_server:wait(),
    ?assertNot(exists(path(Config))),
    ?assertEqual({error, enoent}, shikisha_client:attach(path(Config))).

never_attached(Config) ->
    {ok, Probe} = shikisha_client:connect(path(Config)),
    ok = shikisha_client:close(Probe),
    {ok, Console} = shikisha_client:attach(path(Config)),
    shikisha_server ! idle,
    _ = sys:get_state(shikisha_server),
    ?assert(exists(path(Config))),
    ?assertEqual([], call(Console, sessions)),
    ok = application:stop(shikisha),
    {ok, _} = application:ensure_all_started(shikisha),
    ?assert(exists(path(Config))),
    shikisha_server ! idle,
    ok = shikisha_server:wait(),
    ?assertNot(exists(path(Config))).

%% A title is renamed over the socket, kept in the sessions file and there
%% after a restart. It is the first line of what was sent.
titled(Config) ->
    {ok, Console} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    _ = state(Console, Id, idle),
    ?assertEqual(ok, call(Console, {title, Id, ~"  the parser \nand more"})),
    ?assertMatch([#{id := Id, title := ~"the parser"}], call(Console, sessions)),
    until(fun() -> [Title || #{title := Title} <- saved(Config)] =:= [~"the parser"] end),
    _ = [
        ?assertEqual({error, invalid_text}, call(Console, {title, Id, Bad}))
     || Bad <- [~"", ~"  ", ~"\nsecond", <<255>>, title]
    ],
    ?assertEqual({error, not_found}, call(Console, {title, Id + 1, ~"x"})),
    ?assertEqual({ok, #{saved => 1}}, call(Console, {shutdown, keep})),
    ok = shikisha_server:wait(),
    ok = restart(),
    {ok, Again} = shikisha_client:attach(path(Config)),
    ?assertMatch([#{id := Id, title := ~"the parser"}], call(Again, sessions)),
    ok = call(Again, {send, Id, ~"next"}),
    _ = state(Again, Id, idle),
    ?assertMatch([#{id := Id, title := ~"the parser"}], call(Again, sessions)).

%% A wait is answered when the session waits on the operator: at once when it
%% already does, otherwise at the event that brings it there. The connection
%% serves events meanwhile, and a session that goes is an error.
waits(Config) ->
    Socket = path(Config),
    {ok, Console} = shikisha_client:attach(Socket),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    _ = state(Console, Id, working),
    Waited = waiter(Socket, Id),
    receive
        {waited, Early} -> ct:fail({answered_while_working, Early})
    after 500 -> ok
    end,
    ok = call(Console, {interrupt, Id}),
    ?assertEqual({ok, idle}, answer(Waited)),
    ?assertEqual({ok, idle}, answer(waiter(Socket, Id))),
    ok = call(Console, {send, Id, ~"perm"}),
    ?assertEqual({ok, awaiting_permission}, answer(waiter(Socket, Id))),
    {ok, Slow} = call(Console, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    _ = state(Console, Slow, working),
    Closed = waiter(Socket, Slow),
    timer:sleep(200),
    ok = call(Console, {close, Slow}),
    ?assertEqual({error, not_found}, answer(Closed)),
    ?assertEqual({error, not_found}, answer(waiter(Socket, Slow))),
    Arg = integer_to_list(Id),
    ?assertEqual({0, ~"awaiting_permission\n", <<>>}, shell(Socket, Config, ["wait", Arg])),
    ?assertEqual({0, <<>>, <<>>}, shell(Socket, Config, ["allow", Arg, "req-1"])),
    ?assertEqual({0, ~"idle\n", <<>>}, shell(Socket, Config, ["wait", Arg, "5"])),
    ok = call(Console, {send, Id, ~"slow"}),
    _ = state(Console, Id, working),
    ?assertEqual(
        {1, <<>>, ~"shikisha: the session was still working\n"},
        shell(Socket, Config, ["wait", Arg, "1"])
    ),
    ?assertEqual(
        {1, <<>>, ~"shikisha: that session is gone\n"}, shell(Socket, Config, ["wait", "99"])
    ).

waiter(Socket, Id) ->
    Self = self(),
    spawn_link(fun() ->
        {ok, Client} = shikisha_client:attach(Socket),
        Self ! {waited, self(), call(Client, {wait, Id})}
    end).

answer(Waiter) ->
    receive
        {waited, Waiter, Reply} -> Reply
    after 10000 -> ct:fail(no_answer)
    end.

stop_keeps(Config) ->
    {ok, Console} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    #{os_pid := OsPid} = state(Console, Id, working),
    until(fun() -> [Session || #{session_id := Session} <- saved(Config)] =:= [~"fake-1"] end),
    ok = shikisha_client:watch(Console),
    {ok, Stopper} = shikisha_client:connect(path(Config)),
    ?assertEqual({ok, #{saved => 1}}, call(Stopper, {shutdown, keep})),
    ok = shikisha_server:wait(),
    ok = event(Id, gone),
    until(fun() -> not alive(OsPid) end),
    ?assertEqual([], shikisha:sessions()),
    ?assertNot(exists(path(Config))),
    ?assertEqual({error, stopping}, shikisha_server:attach()),
    ?assertMatch([#{id := Id, session_id := ~"fake-1", title := ~"slow"}], saved(Config)),
    %% A log that is not what the daemon wrote is no log, and is written
    %% anew.
    Log = shikisha_history:path(path(Config), Id),
    ?assertMatch({0, [_ | _]}, shikisha_history:load(Log)),
    ok = file:write_file(Log, ~"damaged"),
    ok = restart(),
    {ok, Again} = shikisha_client:attach(path(Config)),
    ?assertMatch([#{id := Id, state := idle, title := ~"slow"}], call(Again, sessions)),
    Resumed = [[{[yellow], ~"! resumed after the daemon restarted"}]],
    ?assertEqual(Resumed, call(Again, {log, Id})),
    until(fun() -> shikisha_history:load(Log) =:= {0, Resumed} end).

%% The agent of a session is asked for over the socket, saved with it, and
%% the next daemon takes the session up with the same agent.
restart_agent(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    ?assertEqual({error, invalid_agent}, call(Client, {start, #{agent => nobody}})),
    ?assertEqual(
        {error, invalid_mode}, call(Client, {start, #{agent => opencode, mode => ~"plan"}})
    ),
    {ok, Id} = call(Client, {start, #{agent => opencode, cwd => dir(Config), prompt => ~"hi"}}),
    #{agent := opencode, session_id := Session, os_pid := OsPid} = state(Client, Id, idle),
    until(fun() -> [Agent || #{agent := Agent} <- saved(Config)] =:= [opencode] end),
    ok = restart(),
    until(fun() -> not alive(OsPid) end),
    {ok, Again} = shikisha_client:attach(path(Config)),
    ?assertMatch(
        [#{id := Id, agent := opencode, state := idle, session_id := Session, turns := 1}],
        call(Again, sessions)
    ),
    ok = call(Again, {send, Id, ~"back"}),
    #{turns := 2, session_id := Session} = state(Again, Id, idle).

stop_forgets(Config) ->
    {ok, Console} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    #{os_pid := OsPid} = state(Console, Id, working),
    until(fun() -> length(saved(Config)) =:= 1 end),
    {ok, Stopper} = shikisha_client:connect(path(Config)),
    ok = call(Stopper, {shutdown, forget}),
    ok = shikisha_server:wait(),
    until(fun() -> not alive(OsPid) end),
    ?assertEqual([], shikisha:sessions()),
    ?assertNot(exists(path(Config))),
    ?assertEqual([], saved(Config)),
    ?assertNot(filelib:is_dir(shikisha_history:beside(path(Config)))),
    ok = restart(),
    {ok, Again} = shikisha_client:attach(path(Config)),
    ?assertEqual([], call(Again, sessions)).

restart(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi", mode => ~"plan"}}),
    #{session_id := ~"fake-1", cost := Cost, os_pid := OsPid} = state(Client, Id, idle),
    {ok, Closed} = call(Client, {start, #{cwd => dir(Config), prompt => ~"word-kumiba"}}),
    {ok, Unused} = call(Client, {start, #{cwd => dir(Config)}}),
    _ = state(Client, Closed, idle),
    ok = call(Client, {close, Closed}),
    until(fun() -> [Kept || #{id := Kept} <- saved(Config)] =:= [Id, Unused] end),
    ok = restart(),
    until(fun() -> not alive(OsPid) end),
    {ok, Again} = shikisha_client:attach(path(Config)),
    [
        #{
            id := Id,
            state := idle,
            title := ~"hi",
            turns := 1,
            cost := Cost,
            session_id := ~"fake-1",
            mode := ~"plan",
            os_pid := Resumed
        },
        #{id := Unused, state := idle, title := ~"", turns := 0, session_id := undefined}
    ] = call(Again, sessions),
    ?assertNotEqual(OsPid, Resumed),
    %% The lines from before the restart are back, under the numbers they had,
    %% and the log of the closed session is gone with it.
    ?assertEqual(
        [
            [{[bold, cyan], ~"> "}, {[bold], ~"hi"}],
            [{[], ~"echo: hi"}],
            [{[green], ~"✓ done"}],
            [{[yellow], ~"! resumed after the daemon restarted"}]
        ],
        call(Again, {log, Id})
    ),
    ?assertMatch(
        #{first := 0, from := 3, lines := [[{[yellow], <<"! resumed", _/binary>>}]]},
        call(Again, {log, Id, 3})
    ),
    ?assertEqual([], call(Again, {log, Unused})),
    Logs = shikisha_history:beside(path(Config)),
    ?assertEqual(8#700, access(Logs)),
    ?assertEqual(8#600, access(shikisha_history:path(path(Config), Id))),
    {ok, Names} = file:list_dir(Logs),
    ?assertNot(lists:member(integer_to_list(Closed), Names)),
    _ = [
        ?assertEqual(nomatch, binary:match(Kept, ~"kumiba"))
     || Name <- Names, {ok, Kept} <- [file:read_file(filename:join(Logs, Name))]
    ],
    ok = call(Again, {send, Id, ~"back"}),
    until(fun() -> maps:get(turns, info(Again, Id)) =:= 2 end),
    #{model := ~"fake-resumed", mode := ~"plan", cost := More} = state(Again, Id, idle),
    ?assert(More > Cost),
    {ok, Next} = call(Again, {start, #{cwd => dir(Config)}}),
    ?assert(Next > Unused),
    {ok, Stored} = file:read_file(shikisha_store:beside(path(Config))),
    ?assertEqual(nomatch, binary:match(Stored, ~"kumiba")),
    ?assertEqual(nomatch, binary:match(Stored, ~"echo")),
    ?assertEqual(8#600, access(shikisha_store:beside(path(Config)))).

%% A flow at its gate is saved beside the socket and is at its gate again
%% after the daemon restarts, with its sessions and files, and the next flow
%% gets the next id.
flow_restart(Config) ->
    Repo = repo(Config),
    {ok, Flow} = shikisha:start_flow(#{cwd => Repo, task => ~"add x"}),
    #{sessions := Sessions, files := Files} = flow(Flow, at_gate),
    until(fun() ->
        [{Id, State} || #{id := Id, state := State} <- flows_saved(Config)] =:= [{Flow, at_gate}]
    end),
    SpentBefore = saved_spending(Config, Flow, Sessions),
    ok = restart(),
    #{state := at_gate, round := 1, sessions := Sessions, files := Files} = shikisha:flow(Flow),
    [#{spent := SpentAfter}] = [Entry || #{id := Id} = Entry <- flows_saved(Config), Id =:= Flow],
    ?assertEqual(SpentBefore, SpentAfter),
    {ok, Next} = shikisha:start_flow(#{cwd => Repo, task => ~"add y"}),
    ?assertEqual(Flow + 1, Next),
    _ = flow(Next, at_gate),
    ok = shikisha:decide(Flow, approve),
    #{turns := Turns, cost := Cost, seconds := Seconds, tokens := Tokens} = flow(Flow, done),
    {TurnsBefore, CostBefore, TokensBefore} = spent_sums(SpentBefore),
    ?assertEqual(TurnsBefore, Turns),
    ?assertEqual(CostBefore, Cost),
    ?assertEqual(TokensBefore, Tokens),
    ?assert(Turns >= 2),
    ?assertEqual(Turns * 100, Tokens),
    ?assert(Cost > 0),
    ?assert(is_integer(Seconds) andalso Seconds >= 0),
    until(fun() -> [Id || #{id := Id} <- flows_saved(Config)] =:= [Next] end).

%% A restored session whose saved counters are older than the flow's saved
%% spending does not lower it: the done reply still sums what the flows file
%% held at the gate.
flow_restart_spent(Config) ->
    Repo = repo(Config),
    {ok, Flow} = shikisha:start_flow(#{cwd => Repo, task => ~"add x"}),
    #{sessions := Sessions, files := Files} = flow(Flow, at_gate),
    until(fun() ->
        [{Id, State} || #{id := Id, state := State} <- flows_saved(Config)] =:= [{Flow, at_gate}]
    end),
    SpentBefore = saved_spending(Config, Flow, Sessions),
    [Chosen | _] = lowerable(maps:values(Sessions), SpentBefore),
    {SavedTurns, SavedCost, SavedTokens} = maps:get(Chosen, SpentBefore),
    {LoweredTurns, LoweredCost, LoweredTokens} =
        force_saved(Config, Chosen, {SavedTurns - 1, SavedCost / 2, SavedTokens - 100}),
    #{state := at_gate, round := 1, sessions := Sessions, files := Files} = flow(Flow, at_gate),
    #{turns := LoweredTurns, cost := LoweredCost, tokens := LoweredTokens} = shikisha:info(Chosen),
    ok = shikisha:decide(Flow, approve),
    #{turns := Turns, cost := Cost, tokens := Tokens} = flow(Flow, done),
    {TurnsBefore, CostBefore, TokensBefore} = spent_sums(SpentBefore),
    ?assertEqual(TurnsBefore, Turns),
    ?assertEqual(CostBefore, Cost),
    ?assertEqual(TokensBefore, Tokens),
    ?assert(Turns >= 2),
    ?assertEqual(Turns * 100, Tokens),
    ?assert(Cost > 0).

%% A restored session that reports the same turns and tokens as the flow's
%% saved spending but a lower cost is newer, not older: the done reply sums
%% the cost it reports.
flow_restart_fresh_cost(Config) ->
    Repo = repo(Config),
    {ok, Flow} = shikisha:start_flow(#{cwd => Repo, task => ~"add x"}),
    #{sessions := Sessions, files := Files} = flow(Flow, at_gate),
    until(fun() ->
        [{Id, State} || #{id := Id, state := State} <- flows_saved(Config)] =:= [{Flow, at_gate}]
    end),
    SpentBefore = saved_spending(Config, Flow, Sessions),
    [Chosen | _] = lowerable(maps:values(Sessions), SpentBefore),
    {SavedTurns, SavedCost, SavedTokens} = maps:get(Chosen, SpentBefore),
    {LoweredTurns, LoweredCost, LoweredTokens} =
        force_saved(Config, Chosen, {SavedTurns, SavedCost / 2, SavedTokens}),
    #{state := at_gate, round := 1, sessions := Sessions, files := Files} = flow(Flow, at_gate),
    #{turns := LoweredTurns, cost := LoweredCost, tokens := LoweredTokens} = shikisha:info(Chosen),
    ok = shikisha:decide(Flow, approve),
    #{turns := Turns, cost := Cost, tokens := Tokens} = flow(Flow, done),
    {TurnsBefore, _, TokensBefore} = spent_sums(SpentBefore),
    {_, CostAfter, _} =
        spent_sums(SpentBefore#{Chosen := {SavedTurns, LoweredCost, SavedTokens}}),
    ?assertEqual(TurnsBefore, Turns),
    ?assertEqual(TokensBefore, Tokens),
    ?assertEqual(CostAfter, Cost),
    ?assert(Turns >= 2),
    ?assertEqual(Turns * 100, Tokens),
    ?assert(Cost > 0).

%% A flow saved while its reviewer was at work gives the reviewer the same
%% prompt again once the session is back, and goes on to its gate.
flow_resume_step(Config) ->
    Repo = repo(Config),
    {ok, Flow} = shikisha:start_flow(#{cwd => Repo, task => ~"add x"}),
    #{dir := Dir, sessions := #{reviewer := Reviewer}} = flow(Flow, at_gate),
    #{turns := Turns} = shikisha:info(Reviewer),
    ok = application:stop(shikisha),
    Saved = shikisha_flow_store:beside(path(Config)),
    {ok, Bytes} = file:read_file(Saved),
    #{~"flows" := [#{} = Entry]} = Json = json:decode(Bytes),
    Review = <<Dir/binary, "/review-2.md">>,
    Step = #{
        ~"role" => ~"reviewer",
        ~"session" => Reviewer,
        ~"turns" => Turns,
        ~"file" => Review,
        ~"nudged" => false,
        ~"prompt" => <<"Review the plan.\n\nWrite to: ", Review/binary>>
    },
    Working = Entry#{~"state" => ~"reviewing", ~"round" => 2, ~"step" => Step},
    ok = file:write_file(Saved, json:encode(Json#{~"flows" => [Working]})),
    {ok, _} = application:ensure_all_started(shikisha),
    #{round := 2, reason := accepted, files := Files} = flow(Flow, at_gate),
    ?assert(lists:member(~"review-2.md", Files)),
    {ok, Written} = file:read_file(Review),
    accept = shikisha_flow:verdict(Written).

%% A flow waiting for a session is still waiting after a restart, and goes
%% on once there is room.
flow_restart_waiting(Config) ->
    ok = application:set_env(shikisha, max_sessions, 1),
    {ok, Flow} = shikisha:start_flow(#{cwd => repo(Config), task => ~"add x"}),
    #{reason := at_capacity} = flow(Flow, waiting),
    until(fun() -> [State || #{state := State} <- flows_saved(Config)] =:= [waiting] end),
    ok = restart(),
    #{state := waiting, reason := at_capacity} = shikisha:flow(Flow),
    ok = application:set_env(shikisha, max_sessions, 2),
    #{reason := accepted, round := 1} = flow(Flow, at_gate).

forgotten(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Exits} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    {ok, Dies} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    _ = state(Client, Exits, idle),
    _ = state(Client, Dies, idle),
    until(fun() -> length(saved(Config)) =:= 2 end),
    _ = [
        begin
            ok = call(Client, {send, Exits, ~"crash"}),
            until(fun() -> maps:get(restarts, info(Client, Exits)) =:= Restarts end)
        end
     || Restarts <- [1, 2, 3]
    ],
    ok = call(Client, {send, Exits, ~"crash"}),
    _ = state(Client, Exits, exited),
    until(fun() -> [Kept || #{id := Kept} <- saved(Config)] =:= [Dies] end),
    ?assertNot(filelib:is_file(shikisha_history:path(path(Config), Exits))),
    until(fun() -> filelib:is_file(shikisha_history:path(path(Config), Dies)) end),
    {ok, Pid} = shikisha_fleet:pid(Dies),
    exit(Pid, kill),
    until(fun() -> saved(Config) =:= [] end),
    ?assertNot(filelib:is_file(shikisha_history:path(path(Config), Dies))),
    ok = restart(),
    {ok, Again} = shikisha_client:attach(path(Config)),
    ?assertEqual([], call(Again, sessions)).

fleet_restart(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    #{os_pid := OsPid} = state(Client, Id, idle),
    until(fun() -> length(saved(Config)) =:= 1 end),
    [Old] = [Pid || Pid <- [whereis(shikisha_fleet)], is_pid(Pid)],
    exit(Old, kill),
    until(fun() -> is_pid(whereis(shikisha_fleet)) andalso whereis(shikisha_fleet) =/= Old end),
    ?assertMatch([#{id := Id, os_pid := OsPid}], shikisha:sessions()),
    ?assertMatch([#{id := Id, session_id := ~"fake-1"}], saved(Config)),
    ok = call(Client, {send, Id, ~"again"}),
    until(fun() -> [Turns || #{turns := Turns} <- saved(Config)] =:= [2] end).

not_restored(Config) ->
    Gone = filename:join(config(dir, Config), "gone"),
    ok = file:make_dir(Gone),
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, First} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    {ok, Second} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    {ok, Third} = call(Client, {start, #{cwd => unicode:characters_to_binary(Gone)}}),
    _ = state(Client, First, idle),
    _ = state(Client, Second, idle),
    until(fun() -> [Id || #{id := Id} <- saved(Config)] =:= [First, Second, Third] end),
    ok = application:stop(shikisha),
    ok = file:del_dir(Gone),
    ok = application:set_env(shikisha, max_sessions, 1),
    try
        {ok, _} = application:ensure_all_started(shikisha),
        ?assertMatch([#{id := First}], shikisha:sessions()),
        ?assertMatch([#{id := First}, #{id := Second}], saved(Config))
    after
        application:unset_env(shikisha, max_sessions)
    end,
    ok = restart(),
    ?assertMatch([#{id := First}, #{id := Second, state := idle}], shikisha:sessions()),
    {ok, Next} = shikisha:start_session(#{cwd => dir(Config)}),
    ?assert(Next > Second).

%% A file this build cannot read is moved out of the way, not written over.
damaged_file(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    _ = state(Client, Id, idle),
    ok = application:stop(shikisha),
    {0, Before} = shikisha_history:load(shikisha_history:path(path(Config), Id)),
    File = shikisha_store:beside(path(Config)),
    Damaged = ~"{\"sessions\": [{\"id\"",
    ok = file:write_file(File, Damaged),
    {ok, _} = application:ensure_all_started(shikisha),
    ?assertEqual([], shikisha:sessions()),
    ?assertEqual({ok, Damaged}, file:read_file(<<File/binary, ".bad">>)),
    {ok, New} = shikisha:start_session(#{cwd => dir(Config), prompt => ~"other"}),
    until(fun() -> [Kept || #{id := Kept, turns := 1} <- saved(Config)] =:= [New] end),
    %% The logs of its sessions are moved aside with it, and a new session
    %% with the same id does not write over one.
    Aside = <<(shikisha_history:beside(path(Config)))/binary, ".bad">>,
    ?assertEqual(
        {0, Before}, shikisha_history:load(<<Aside/binary, "/", (integer_to_binary(Id))/binary>>)
    ).

%% The log of a closed session is gone at once, and a log no session owns is
%% gone when the daemon starts.
orphans(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    _ = state(Client, Id, idle),
    Log = shikisha_history:path(path(Config), Id),
    until(fun() -> filelib:is_file(Log) end),
    ok = call(Client, {close, Id}),
    ?assertNot(filelib:is_file(Log)),
    Orphan = shikisha_history:path(path(Config), 99),
    {ok, _} = shikisha_history:save(Orphan, 0, [[{[], ~"stale"}]]),
    ok = restart(),
    ?assertNot(filelib:is_file(Orphan)).

%% A saved session whose directory is gone is dropped, and its log with it.
gone_directory(Config) ->
    Cwd = filename:join(dir(Config), "gone"),
    ok = file:make_dir(Cwd),
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => unicode:characters_to_binary(Cwd), prompt => ~"hi"}}),
    _ = state(Client, Id, idle),
    Log = shikisha_history:path(path(Config), Id),
    until(fun() -> filelib:is_file(Log) andalso length(saved(Config)) =:= 1 end),
    ok = application:stop(shikisha),
    ?assert(filelib:is_file(Log)),
    ok = file:del_dir_r(Cwd),
    {ok, _} = application:ensure_all_started(shikisha),
    ?assertEqual([], shikisha:sessions()),
    ?assertNot(filelib:is_file(Log)).

newer_file(Config) ->
    ok = application:stop(shikisha),
    File = shikisha_store:beside(path(Config)),
    Newer = ~"{\"version\":2,\"sessions\":[{\"id\":1,\"cwd\":\"/tmp\"}]}",
    ok = file:write_file(File, Newer),
    {ok, _} = application:ensure_all_started(shikisha),
    ?assertEqual([], shikisha:sessions()),
    ?assertEqual({ok, Newer}, file:read_file(<<File/binary, ".bad">>)).

%% The request a console from before saved sessions sends. That console says
%% every session is closed.
old_stop(Config) ->
    {ok, Console} = shikisha_client:attach(path(Config)),
    {ok, _} = call(Console, {start, #{cwd => dir(Config), prompt => ~"hi"}}),
    until(fun() -> length(saved(Config)) =:= 1 end),
    {ok, Stopper} = shikisha_client:connect(path(Config)),
    ?assertEqual(ok, call(Stopper, shutdown)),
    ok = shikisha_server:wait(),
    ?assertEqual([], saved(Config)).

%% Only the session's own process may change what is saved about it.
%% What a connection has waiting that a session changed goes to its console
%% as one event, and an event of another kind is not held back by it.
batched(Config) ->
    {ok, Console} = shikisha_client:attach(path(Config)),
    ok = shikisha_client:watch(Console),
    [Conn] = pg:get_members(shikisha, watchers) -- [whereis(shikisha_notify)],
    true = erlang:suspend_process(Conn),
    _ = [Conn ! {shikisha, 7, changed} || _ <- lists:seq(1, 500)],
    Conn ! {shikisha, 8, gone},
    _ = [Conn ! {shikisha, 7, changed} || _ <- lists:seq(1, 500)],
    true = erlang:resume_process(Conn),
    ?assertEqual([{7, changed}, {8, gone}], received([])).

keep_from_stranger(Config) ->
    {ok, Id} = shikisha:start_session(#{cwd => dir(Config), prompt => ~"hi"}),
    until(fun() -> [Turns || #{turns := Turns} <- saved(Config)] =:= [1] end),
    [Entry] = saved(Config),
    ok = shikisha_fleet:keep(Entry#{turns := 99}),
    ok = shikisha_fleet:keep(Entry#{id := Id + 1}),
    ok = shikisha_fleet:forget(Id),
    _ = shikisha_fleet:pids(),
    ?assertEqual([Entry], saved(Config)).

%% What a session did while the fleet was busy stopping is still saved.
stop_keeps_latest(Config) ->
    {ok, Id} = shikisha:start_session(#{cwd => dir(Config), prompt => ~"hi"}),
    until(fun() -> [Turns || #{turns := Turns} <- saved(Config)] =:= [1] end),
    {ok, Pid} = shikisha_fleet:pid(Id),
    Fleet = whereis(shikisha_fleet),
    true = is_pid(Fleet),
    ok = sys:suspend(Fleet),
    Self = self(),
    _ = spawn(fun() -> Self ! {stopped, shikisha_fleet:stop_all(keep)} end),
    until(fun() -> process_info(Fleet, message_queue_len) =/= {message_queue_len, 0} end),
    ok = shikisha_session:request(Pid, {send, ~"again"}),
    until(fun() -> maps:get(turns, shikisha_session:request(Pid, info)) =:= 2 end),
    ok = sys:resume(Fleet),
    receive
        {stopped, Kept} -> ?assertEqual(1, Kept)
    after 10000 -> ct:fail(no_stop)
    end,
    ?assertMatch([#{turns := 2}], saved(Config)).

%% What a session gets back from the file cannot be passed to start.
start_ignores_saved_fields(Config) ->
    {ok, Id} = start(#{cwd => dir(Config), session_id => ~"smuggled", title => ~"t", turns => 5}),
    ?assertMatch(#{session_id := undefined, title := ~"", turns := 0}, shikisha:info(Id)).

%% Extra arguments are not in the file, so a session that has them is not.
args_not_saved(Config) ->
    {ok, Plain} = start(#{cwd => dir(Config), prompt => ~"hi"}),
    {ok, Flagged} = start(#{cwd => dir(Config), prompt => ~"hi", args => ["--verbose"]}),
    until(fun() -> [Turns || #{turns := Turns} <- shikisha:sessions()] =:= [1, 1] end),
    until(fun() -> [Id || #{id := Id, turns := 1} <- saved(Config)] =:= [Plain] end),
    ?assertEqual(1, shikisha_fleet:stop_all(keep)),
    ?assertMatch([#{id := Plain}], saved(Config)),
    ?assert(Flagged > Plain).

version(Config) ->
    {ok, Old} = shikisha_client:connect(path(Config)),
    Mine = shikisha_conn:version(),
    ?assertEqual({error, {version, Mine}}, call(Old, {hello, Mine + 1})),
    ok = shikisha_client:close(Old),
    {ok, _} = shikisha_client:attach(path(Config)).

bad_requests(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    Bad = [
        nonsense,
        {start, nope},
        {send, ~"1", ~"hi"},
        {log, all},
        {log, 1, -1},
        {log, 1, all},
        {allow, []},
        {allow, 1},
        {allow, 1, request},
        {allow, one, ~"r"},
        {mode, ~"1", ~"auto"},
        {deny, 1},
        {deny, one, ~"r"},
        {deny, 1, [~"r"], ~"no"}
    ],
    _ = [
        ?assertEqual({error, unsupported}, call(Client, Request))
     || Request <- Bad
    ],
    {ok, Socket} = gen_tcp:connect({local, path(Config)}, 0, [binary, {packet, 4}, {active, false}]),
    ok = gen_tcp:send(Socket, ~"not a term"),
    ?assertEqual({reply, {error, unsupported}}, reply(Socket)),
    ok = gen_tcp:send(Socket, <<131, 100, 0, 22, "shikisha_no_such_atom_">>),
    ?assertEqual({reply, {error, unsupported}}, reply(Socket)),
    ok = gen_tcp:send(Socket, term_to_binary(lists:duplicate(1000, a), [compressed])),
    ?assertEqual({reply, {error, unsupported}}, reply(Socket)),
    Invalid = [
        {start, #{cwd => dir(Config), model => fake}},
        {start, #{cwd => dir(Config), model => <<255>>}},
        {start, #{cwd => dir(Config), prompt => <<"hi", 255>>}}
    ],
    _ = [
        ?assertEqual({error, invalid_text}, call(Client, Request))
     || Request <- Invalid
    ],
    ?assertEqual([], call(Client, sessions)),
    {ok, Id} = call(
        Client, {start, #{cwd => dir(Config), args => ["--resume", "smuggled"]}}
    ),
    ?assertEqual({error, invalid_text}, call(Client, {send, Id, <<255>>})),
    ?assertEqual({error, invalid_text}, call(Client, {send, Id, 2})),
    ok = call(Client, {send, Id, ~"hi"}),
    #{session_id := ~"fake-1"} = state(Client, Id, idle).

stale_socket(Config) ->
    Path = path(Config),
    ok = application:stop(shikisha),
    {Pid, Ref} = spawn_monitor(fun() ->
        {ok, _} = gen_tcp:listen(0, [{ifaddr, {local, Path}}]),
        exit(kill)
    end),
    receive
        {'DOWN', Ref, process, Pid, _} -> ok
    end,
    ?assert(exists(Path)),
    {ok, _} = application:ensure_all_started(shikisha),
    {ok, Client} = shikisha_client:attach(Path),
    ?assertEqual([], call(Client, sessions)).

not_a_socket(Config) ->
    Path = path(Config),
    ok = application:stop(shikisha),
    ok = file:write_file(Path, ~"notes"),
    ?assertMatch({error, _}, application:ensure_all_started(shikisha)),
    ?assertEqual({ok, ~"notes"}, file:read_file(Path)).

shared_directory(Config) ->
    Path = path(Config),
    Dir = filename:dirname(Path),
    ok = application:stop(shikisha),
    ok = file:change_mode(Dir, 8#755),
    ?assertEqual({error, {shared_directory, Dir}}, shikisha_client:attach(Path)),
    ?assertMatch({error, _}, application:ensure_all_started(shikisha)),
    ?assertNot(exists(Path)).

daemon(Config) ->
    ok = application:stop(shikisha),
    Dir = config(dir, Config),
    Path = Dir ++ "/daemon.sock",
    Env = [
        {"SHIKISHA_SOCKET", Path},
        {"SHIKISHA_CLAUDE", "escript " ++ config(fake, Config)},
        {"XDG_CACHE_HOME", Dir},
        {"HOME", Dir}
    ],
    Node = fun() ->
        {ok, Peer, _} = peer:start(#{
            connection => standard_io,
            env => Env,
            args => ["-pa", ebin()]
        }),
        ok = peer:call(Peer, application, set_env, [shikisha, min_free_mb, 0, [{persistent, true}]]),
        ok = peer:cast(Peer, shikisha, main, [["daemon"]]),
        {Peer, monitor(process, Peer)}
    end,
    {_, First} = Node(),
    until(fun() -> exists(Path) end),
    {ok, Console} = shikisha_client:attach(Path),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    #{os_pid := OsPid} = state(Console, Id, working),
    ok = shikisha_client:close(Console),

    {_, Second} = Node(),
    receive
        {'DOWN', Second, process, _, _} -> ok
    after 10000 -> ct:fail(second_daemon_stayed)
    end,

    {ok, Again} = shikisha_client:attach(Path),
    #{state := working, os_pid := OsPid} = info(Again, Id),
    {ok, Stopper} = shikisha_client:connect(Path),
    _ = call(Stopper, {shutdown, keep}),
    receive
        {'DOWN', First, process, _, _} -> ok
    after 10000 -> ct:fail(daemon_stayed)
    end,
    until(fun() -> not alive(OsPid) end),
    ?assertNot(exists(Path)),

    {_, Third} = Node(),
    until(fun() ->
        {ok, Back} = shikisha_client:attach(Path),
        [#{id := Id, state := idle, title := ~"slow"}] = call(Back, sessions),
        true
    end),
    {ok, Forgetter} = shikisha_client:connect(Path),
    _ = call(Forgetter, {shutdown, forget}),
    receive
        {'DOWN', Third, process, _, _} -> ok
    after 10000 -> ct:fail(third_daemon_stayed)
    end,
    ?assert(filelib:is_regular(shikisha_store:beside(Path))),
    ?assertEqual({ok, []}, shikisha_store:load(shikisha_store:beside(Path))).

%% An answer over the socket is for the request it names.
answers(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"two"}}),
    until(fun() -> length(maps:get(pending, info(Client, Id))) =:= 2 end),
    #{pending := [#{id := First}, #{id := Second}]} = info(Client, Id),
    ?assertEqual({error, another_request}, call(Client, {allow, Id, Second})),
    ?assertEqual({error, another_request}, call(Client, {deny, Id, Second})),
    ?assertEqual({error, another_request}, call(Client, {deny, Id, Second, ~"no"})),
    #{pending := [_, _]} = info(Client, Id),
    ok = call(Client, {deny, Id, First}),
    ok = call(Client, {allow, Id, Second}),
    #{pending := []} = state(Client, Id, idle),
    ?assertEqual({error, nothing_pending}, call(Client, {allow, Id, Second})),
    ?assertEqual({error, not_found}, call(Client, {allow, Id + 1, Second})),
    {ok, Asks} = call(Client, {start, #{cwd => dir(Config), prompt => ~"ask"}}),
    #{pending := [#{id := Request}]} = state(Client, Asks, awaiting_permission),
    Answers = #{~"Tea or coffee?" => ~"Tea", ~"Which days?" => ~"Mon"},
    ?assertEqual({error, another_request}, call(Client, {answer, Asks, ~"req-z", Answers})),
    ?assertEqual({error, not_answers}, call(Client, {answer, Asks, Request, #{}})),
    ok = call(Client, {answer, Asks, Request, Answers}),
    #{pending := []} = state(Client, Asks, idle).

%% The environment sets the admission limits of a daemon, and a value that is
%% no whole number keeps the limit it had. It lists the models an agent may
%% be given too.
limits(Config) ->
    ok = application:stop(shikisha),
    {Peer, Path, Down} = limited(Config, "limits", [
        {"SHIKISHA_MAX_SESSIONS", "1"}, {"SHIKISHA_MIN_FREE_MB", "0"}
    ]),
    ?assertEqual({ok, 0}, peer:call(Peer, application, get_env, [shikisha, min_free_mb])),
    ?assertEqual(undefined, peer:call(Peer, application, get_env, [shikisha, models])),
    {ok, Client} = shikisha_client:attach(Path),
    {ok, _} = call(Client, {start, #{cwd => dir(Config)}}),
    ?assertEqual({error, {at_capacity, 1}}, call(Client, {start, #{cwd => dir(Config)}})),
    stopped(Path, Down),
    {Kept, KeptPath, KeptDown} = limited(Config, "kept", [
        {"SHIKISHA_MIN_FREE_MB", "lots"}, {"SHIKISHA_OPENCODE_MODELS", "berget/a, --b,berget/c"}
    ]),
    ?assertEqual(
        {ok, #{opencode => [~"berget/a", ~"berget/c"]}},
        peer:call(Kept, application, get_env, [shikisha, models])
    ),
    {ok, [_ | _] = Spec} = peer:call(Kept, application, get_key, [shikisha, env]),
    ?assertEqual(
        {ok, proplists:get_value(min_free_mb, Spec)},
        peer:call(Kept, application, get_env, [shikisha, min_free_mb])
    ),
    stopped(KeptPath, KeptDown).

limited(Config, Name, Limits) ->
    Dir = config(dir, Config),
    Path = Dir ++ "/" ++ Name ++ ".sock",
    {ok, Peer, _} = peer:start(#{
        connection => standard_io,
        env => [
            {"SHIKISHA_SOCKET", Path},
            {"SHIKISHA_CLAUDE", "escript " ++ config(fake, Config)},
            {"XDG_CACHE_HOME", Dir},
            {"HOME", Dir}
            | Limits
        ],
        args => ["-pa", ebin()]
    }),
    Down = monitor(process, Peer),
    ok = peer:cast(Peer, shikisha, main, [["daemon"]]),
    until(fun() -> exists(Path) end),
    {Peer, Path, Down}.

stopped(Path, Down) ->
    {ok, Stopper} = shikisha_client:connect(Path),
    _ = call(Stopper, {shutdown, forget}),
    receive
        {'DOWN', Down, process, _, _} -> ok
    after 10000 -> ct:fail(daemon_stayed)
    end.

%% What a command asks the daemon and what it prints for the answer.
commands(Config) ->
    {ok, Client} = shikisha_client:attach(path(Config)),
    ?assertEqual({ok, []}, command(Client, ["ls"])),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"long"}}),
    _ = state(Client, Id, awaiting_permission),
    Arg = integer_to_list(Id),
    {ok, Asking} = command(Client, ["ls"]),
    ?assertEqual(
        iolist_to_binary([
            Arg,
            ~"\tawaiting_permission\tdefault\t0\t0.00\t",
            dir(Config),
            ~"\treq-1\tBash echo hi…\tlong\tclaude\tfake\t-\n"
        ]),
        iolist_to_binary(Asking)
    ),
    {ok, Shown} = command(Client, ["show", Arg]),
    ?assertEqual(
        ~"req-1\tBash\ncommand:\n  echo hi\n  rm -rf x\ndescription: Say hi\n",
        iolist_to_binary(Shown)
    ),
    {ok, Json} = command(Client, ["show", Arg, "--json"]),
    JsonLine = iolist_to_binary(Json),
    #{
        ~"request" := ~"req-1",
        ~"tool" := ~"Bash",
        ~"input" := #{~"command" := ~"echo hi\nrm -rf x", ~"description" := ~"Say hi"}
    } = json:decode(binary:part(JsonLine, 0, byte_size(JsonLine) - 1)),
    Refused = {error, ~"that is not the request that is waiting now, read it again"},
    ?assertEqual(Refused, command(Client, ["allow", Arg, "req-9"])),
    ?assertEqual(Refused, command(Client, ["deny", Arg, "req-9", "no"])),
    ?assertEqual({ok, []}, command(Client, ["deny", Arg, "req-1", "not", "now"])),
    _ = state(Client, Id, idle),
    Log = [iolist_to_binary([Text || {_, Text} <- Line]) || Line <- call(Client, {log, Id})],
    ?assert(lists:member(~"denied: not now", Log)),
    Nothing = {error, ~"no permission request is waiting"},
    ?assertEqual(Nothing, command(Client, ["allow", Arg, "req-1"])),
    ?assertEqual(Nothing, command(Client, ["show", Arg])),
    ?assertEqual({ok, []}, command(Client, ["send", Arg, "perm"])),
    _ = state(Client, Id, awaiting_permission),
    ?assertEqual({ok, []}, command(Client, ["allow", Arg, "req-1"])),
    #{turns := 2} = state(Client, Id, idle),
    {ok, Idle} = command(Client, ["ls"]),
    ?assertEqual(
        iolist_to_binary([
            Arg, ~"\tidle\tdefault\t2\t0.01\t", dir(Config), ~"\t-\t-\tlong\tclaude\tfake\t-\n"
        ]),
        iolist_to_binary(Idle)
    ),
    Gone = {error, ~"that session is gone"},
    ?assertEqual(Gone, command(Client, ["send", "99", "hi"])),
    ?assertEqual(Gone, command(Client, ["deny", "99", "req-1"])),
    ?assertEqual(Gone, command(Client, ["show", "99"])).

%% The contract a script relies on: the exit status, and what goes to stdout
%% and what to stderr.
shell(Config) ->
    Socket = path(Config),
    {ok, Client} = shikisha_client:attach(Socket),
    ?assertEqual({0, <<>>, <<>>}, shell(Socket, Config, ["ls"])),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config), prompt => ~"perm"}}),
    _ = state(Client, Id, awaiting_permission),
    Arg = integer_to_list(Id),
    {0, Listed, <<>>} = shell(Socket, Config, ["ls"]),
    ?assertMatch(
        [
            _,
            ~"awaiting_permission",
            _,
            _,
            _,
            _,
            ~"req-1",
            ~"Bash touch x",
            ~"perm",
            ~"claude",
            ~"fake",
            ~"-\n"
        ],
        fields(Listed)
    ),
    ?assertEqual(
        {0, ~"req-1\tBash\ncommand: touch x\n", <<>>}, shell(Socket, Config, ["show", Arg])
    ),
    ?assertEqual(
        {1, <<>>, ~"shikisha: that is not the request that is waiting now, read it again\n"},
        shell(Socket, Config, ["allow", Arg, "req-2"])
    ),
    #{state := awaiting_permission} = info(Client, Id),
    ?assertEqual({0, <<>>, <<>>}, shell(Socket, Config, ["allow", Arg, "req-1"])),
    _ = state(Client, Id, idle),
    ?assertEqual(
        {1, <<>>, ~"shikisha: no permission request is waiting\n"},
        shell(Socket, Config, ["deny", Arg, "req-1"])
    ),
    ?assertEqual(
        {1, <<>>, ~"shikisha: that session is gone\n"}, shell(Socket, Config, ["send", "99", "hi"])
    ),
    _ = [
        begin
            {Status, Out, Usage} = shell(Socket, Config, Args),
            ?assertEqual({64, <<>>}, {Status, Out}),
            ?assertMatch(<<"usage: shikisha ", _/binary>>, Usage)
        end
     || Args <- [
            ["nonsense"],
            ["allow", Arg],
            ["send", "+1", "hi"],
            ["ls", <<255>>],
            ["new", dir(Config), "--mode", "plan"]
        ]
    ],
    {0, Opened, <<>>} = shell(Socket, Config, ["new", dir(Config), "hi"]),
    [Line, <<>>] = binary:split(Opened, ~"\n"),
    #{title := ~"hi"} = state(Client, binary_to_integer(Line), idle),
    ?assertEqual({0, <<>>, <<>>}, shell(Socket, Config, ["close", Line])),
    until(fun() -> [Other || #{id := Other} <- call(Client, sessions)] =:= [Id] end),
    ?assertEqual(
        {1, <<>>, ~"shikisha: that session is gone\n"}, shell(Socket, Config, ["close", Line])
    ),
    ?assertEqual(
        {1, <<>>, ~"shikisha: that permission mode cannot be set from here\n"},
        shell(Socket, Config, ["new", "--mode", "bogus", dir(Config)])
    ),
    Nowhere = filename:join(config(dir, Config), "nowhere/sock"),
    ?assertEqual(
        {1, <<>>, ~"shikisha: no daemon is running\n"}, shell(Nowhere, Config, ["ls"])
    ),
    ?assertNot(exists(filename:dirname(Nowhere))).

%% A plan flow from the shell: started, waited on, listed and approved.
shell_flow(Config) ->
    Socket = path(Config),
    {0, Started, <<>>} = shell(Socket, Config, ["flow", "plan", dir(Config), "add", "x"]),
    [Id, <<>>] = binary:split(Started, ~"\n"),
    Arg = binary_to_list(Id),
    ?assertEqual({0, ~"at_gate\n", <<>>}, shell(Socket, Config, ["flow", "wait", Arg, "60"])),
    {0, Listed, <<>>} = shell(Socket, Config, ["flows"]),
    ?assertMatch(
        [
            Id,
            ~"at_gate",
            ~"1",
            ~"accepted",
            _,
            <<"opencode:", _/binary>>,
            <<"vibe:", _/binary>>,
            _,
            ~"plan",
            ~"-",
            ~"-",
            ~"2",
            <<"0.", _/binary>>,
            _,
            ~"-",
            ~"-",
            ~"-",
            ~"200",
            ~"-",
            ~"-"
        ],
        fields(string:trim(Listed))
    ),
    %% A console's status carries the flows, for its inbox.
    {ok, Console} = shikisha_client:attach(Socket),
    Flow = binary_to_integer(Id),
    ?assertMatch(#{flows := [#{id := Flow, state := at_gate}]}, call(Console, status)),
    ok = shikisha_client:close(Console),
    ?assertEqual(
        {1, <<>>, ~"shikisha: author and reviewer are of the same model family\n"},
        shell(Socket, Config, [
            "flow", "plan", "--author", "vibe", "--reviewer", "vibe", dir(Config), "x"
        ])
    ),
    ?assertMatch(
        {64, <<>>, <<"usage:", _/binary>>}, shell(Socket, Config, ["flow", "plan", dir(Config)])
    ),
    ?assertEqual(
        {1, <<>>, ~"shikisha: that flow is gone\n"},
        shell(Socket, Config, ["flow", "approve", "99"])
    ),
    ?assertEqual(
        {0, ~"a plan\n", <<>>},
        shell(Socket, Config, ["flow", "show", Arg, "plan-1.md"])
    ),
    ?assertEqual(
        {1, <<>>, ~"shikisha: that file is not one the flow has read\n"},
        shell(Socket, Config, ["flow", "show", Arg, "no_such_file.md"])
    ),
    ?assertEqual(
        {1, <<>>, ~"shikisha: that flow is gone\n"},
        shell(Socket, Config, ["flow", "show", "9999", "plan-1.md"])
    ),
    %% Approving closes the flow's sessions, and a daemon with no session
    %% and no console stops, as it does for sessions closed by hand.
    ?assertEqual({0, <<>>, <<>>}, shell(Socket, Config, ["flow", "approve", Arg])).

%% The locale decides nothing: arguments are UTF-8 and so is what is printed.
shell_locale(Config) ->
    Socket = path(Config),
    {ok, Client} = shikisha_client:attach(Socket),
    {ok, Id} = call(Client, {start, #{cwd => dir(Config)}}),
    Arg = integer_to_list(Id),
    Env = [{"LANG", "C"}, {"LC_ALL", "C"}],
    ?assertEqual({0, <<>>, <<>>}, shell(Socket, Config, ["send", Arg, ~"日本語 ok"], Env)),
    #{title := ~"日本語 ok"} = state(Client, Id, idle),
    {0, Listed, <<>>} = shell(Socket, Config, ["ls"], Env),
    ?assertMatch(
        [_, ~"idle", _, _, _, _, ~"-", ~"-", ~"日本語 ok", ~"claude", ~"fake", ~"-\n"],
        fields(Listed)
    ).

%% A daemon from another build, and one that never answers.
shell_stranger(Config) ->
    Dir = filename:join(config(dir, Config), "stranger"),
    ok = file:make_dir(Dir),
    ok = file:change_mode(Dir, 8#700),
    Socket = filename:join(Dir, "sock"),
    {ok, Listen} = gen_tcp:listen(0, [
        binary, {packet, 4}, {active, false}, {ifaddr, {local, Socket}}
    ]),
    _ = stranger(Listen, {error, {version, 99}}),
    {1, <<>>, Version} = shell(Socket, Config, ["ls"]),
    ?assertMatch(<<"shikisha: the running daemon speaks protocol 99, ", _/binary>>, Version),
    _ = stranger(Listen, silent),
    ?assertEqual(
        {1, <<>>, ~"shikisha: the daemon did not answer\n"}, shell(Socket, Config, ["ls"])
    ),
    _ = stranger(Listen, ok),
    ?assertEqual(
        {1, <<>>, ~"shikisha: the daemon gave an answer this build does not know\n"},
        shell(Socket, Config, ["ls"])
    ),
    gen_tcp:close(Listen).

%% Answers the first frame of one connection, then every later one the same.
stranger(Listen, Reply) ->
    spawn_link(fun() ->
        {ok, Socket} = gen_tcp:accept(Listen),
        strange(Socket, Reply)
    end).

strange(Socket, Reply) ->
    case gen_tcp:recv(Socket, 0) of
        {ok, _Frame} when Reply =:= silent ->
            strange(Socket, Reply);
        {ok, _Frame} ->
            ok = gen_tcp:send(Socket, term_to_binary({reply, Reply})),
            strange(Socket, Reply);
        {error, _} ->
            ok
    end.

command(Client, Args) ->
    {ok, Command} = shikisha_cli:command(Args, ~"/"),
    shikisha_cli:reply(Command, call(Client, shikisha_cli:request(Command))).

shell(Socket, Config, Args) ->
    shell(Socket, Config, Args, []).

%% Runs the entry point as the escript does, in a node of its own, with the
%% flags of `escript_emu_args`. Answers the status, stdout and stderr.
shell(Socket, Config, Args, Env) ->
    Errors = config(priv_dir, Config) ++ "/stderr",
    Erl = filename:join([code:root_dir(), "bin", "erl"]),
    Command =
        [Erl, "-noshell", "+fnu", "-boot", "no_dot_erlang", "-pa", ebin()] ++
            ["-shikisha", "answer_ms", "1500"] ++
            ["-eval", "shikisha:main(init:get_plain_arguments())", "-extra" | Args],
    Port = open_port({spawn_executable, "/bin/sh"}, [
        {args, ["-c", "exec \"$@\" 2>\"$ERRORS\"", "sh" | [bytes(Word) || Word <- Command]]},
        {env, [{"SHIKISHA_SOCKET", Socket}, {"ERRORS", Errors} | Env]},
        exit_status,
        binary
    ]),
    {Status, Output} = output(Port, <<>>),
    {ok, Written} = file:read_file(Errors),
    {Status, Output, Written}.

output(Port, Output) ->
    receive
        {Port, {data, Bytes}} -> output(Port, <<Output/binary, Bytes/binary>>);
        {Port, {exit_status, Status}} -> {Status, Output}
    after 30000 -> ct:fail(shell_did_not_exit)
    end.

bytes(Word) when is_binary(Word) -> Word;
bytes(Word) -> unicode:characters_to_binary(Word).

fields(Line) ->
    binary:split(Line, ~"\t", [global]).

reload(Config) ->
    {ok, Console} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    #{os_pid := OsPid} = state(Console, Id, working),
    {ok, Shell} = shikisha_client:connect(path(Config)),
    ?assertEqual({error, no_escript}, call(Shell, reload)),
    {ok, shikisha_probe, Probe} = compile:forms([{attribute, 1, module, shikisha_probe}], [binary]),
    Build = build(Config, [{shikisha_probe, Probe}]),
    ok = application:set_env(shikisha, escript, Build),
    try
        ?assertEqual(
            {ok, #{loaded => [shikisha_probe], detached => false, path => Build}},
            call(Shell, reload)
        ),
        ?assertEqual({ok, #{loaded => [], detached => false}}, reloaded(Shell)),
        %% A build that any user may write to is not loaded.
        ok = file:change_mode(Build, 8#666),
        ?assertEqual({error, {shared_build, Build}}, call(Shell, reload)),
        ?assertMatch(#{state := working, os_pid := OsPid}, info(Console, Id))
    after
        ok = application:unset_env(shikisha, escript),
        _ = code:purge(shikisha_probe),
        _ = code:delete(shikisha_probe)
    end.

%% A daemon of its own, so that the modules it runs are the ones on disk and
%% not the ones cover compiled. It takes a second build of the modules that
%% hold a process, and then the first build again: every process has to have
%% left the first for that.
reload_daemon(Config) ->
    {Peer, Path, Down} = peer_daemon(Config),
    {ok, Console} = shikisha_client:attach(Path),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    #{os_pid := OsPid} = state(Console, Id, working),

    Modules = [shikisha, shikisha_conn, shikisha_fleet, shikisha_server, shikisha_session],
    Loaded = {ok, #{loaded => Modules, detached => false}},
    Second = build(Config, [{Module, compiled(Module)} || Module <- Modules]),
    ok = peer:call(Peer, application, set_env, [shikisha, escript, Second]),
    {ok, Shell} = shikisha_client:connect(Path),
    ?assertEqual(Loaded, reloaded(Shell)),
    ?assertMatch(#{state := working, os_pid := OsPid}, info(Console, Id)),

    First = build(Config, [{Module, original(Module)} || Module <- Modules]),
    ok = peer:call(Peer, application, set_env, [shikisha, escript, First]),
    {ok, Again} = shikisha_client:connect(Path),
    until(fun() -> reloaded(Again) =:= Loaded end, 500),
    ?assertMatch(#{state := working, os_pid := OsPid}, info(Console, Id)),
    ?assertEqual({ok, #{loaded => [], detached => false}}, reloaded(Shell)),

    _ = call(Shell, shutdown),
    receive
        {'DOWN', Down, process, _, _} -> ok
    after 10000 -> ct:fail(daemon_stayed)
    end,
    until(fun() -> not alive(OsPid) end).

%% A session that does not pause in time: nothing is loaded, and the fleet
%% and the sessions run on, also when the connection that asked is killed
%% while the swap waits.
reload_slow(Config) ->
    {Peer, Path, Down} = peer_daemon(Config),
    {ok, Console} = shikisha_client:attach(Path),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    #{os_pid := OsPid} = state(Console, Id, working),
    Modules = [shikisha_fleet, shikisha_session],
    Build = build(Config, [{Module, compiled(Module)} || Module <- Modules]),
    ok = peer:call(Peer, application, set_env, [shikisha, escript, Build]),
    Before = peer:call(Peer, shikisha_session, module_info, [md5]),
    Keeper = eval(
        Peer,
        "[Pid] = shikisha_session_sup:pids(),"
        "spawn(fun() -> true = erlang:suspend_process(Pid), receive stop -> ok end end)."
    ),

    Test = self(),
    {ok, Shell} = shikisha_client:connect(Path),
    _ = spawn_link(fun() -> Test ! {asked, call(Shell, reload)} end),
    Asking =
        "[P || P <- processes(), process_info(P, current_function) =:= "
        "{current_function, {shikisha_reload, run, 1}}].",
    until(fun() -> length(eval(Peer, Asking)) =:= 1 end),
    [Conn] = eval(Peer, Asking),
    true = peer:call(Peer, erlang, exit, [Conn, kill]),
    receive
        {asked, Reply} -> ?assertEqual({error, disconnected}, Reply)
    after 5000 -> ct:fail(connection_stayed)
    end,
    %% The swap goes on without its caller and still holds the lock. The
    %% fleet is not held while the session is waited for: a console that asks
    %% it something has its answer.
    {ok, Other} = shikisha_client:connect(Path),
    ?assertEqual({error, reloading}, call(Other, reload)),
    ?assertEqual({error, not_found}, call(Console, {log, Id + 1})),
    until(fun() -> call(Other, reload) =/= {error, reloading} end, 500),
    ?assertEqual({error, {slow, [shikisha_session]}}, call(Other, reload)),
    ?assertEqual(Before, peer:call(Peer, shikisha_session, module_info, [md5])),

    stop = peer:call(Peer, erlang, send, [Keeper, stop]),
    ?assertMatch(#{state := working, os_pid := OsPid}, info(Console, Id)),
    ?assertEqual({ok, #{loaded => Modules, detached => false}}, reloaded(Other)),
    ?assertMatch(#{state := working, os_pid := OsPid}, info(Console, Id)),
    ?assertNotEqual(Before, peer:call(Peer, shikisha_session, module_info, [md5])),

    _ = call(Other, shutdown),
    receive
        {'DOWN', Down, process, _, _} -> ok
    after 10000 -> ct:fail(daemon_stayed)
    end,
    until(fun() -> not alive(OsPid) end).

%% What a reload does besides loading: the state goes through `code_change`,
%% a `code_change` that fails is reported, and a build that speaks another
%% protocol disconnects the consoles but not the one that asked.
reload_carries(Config) ->
    {Peer, Path, Down} = peer_daemon(Config),
    {ok, Console} = shikisha_client:attach(Path),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config), prompt => ~"slow"}}),
    #{os_pid := OsPid} = state(Console, Id, working),
    {ok, Shell} = shikisha_client:connect(Path),
    Kept = ~"code_change(_Vsn, State, _Extra) ->\n    {ok, State}.",
    Carry = fun(Result) ->
        Changed = <<"code_change(_Vsn, State, _Extra) ->\n    ", Result/binary, ".">>,
        Build = build(Config, [{shikisha_fleet, patched(Config, shikisha_fleet, Kept, Changed)}]),
        ok = peer:call(Peer, application, set_env, [shikisha, escript, Build])
    end,

    ok = Carry(~"{ok, State#{carried => true}}"),
    Fleet = {ok, #{loaded => [shikisha_fleet], detached => false}},
    until(fun() -> reloaded(Shell) =:= Fleet end, 500),
    ?assertMatch(#{carried := true}, peer:call(Peer, sys, get_state, [shikisha_fleet])),

    ok = Carry(~"{error, nope}"),
    Lost = {error, {state, [shikisha_fleet]}},
    until(fun() -> call(Shell, reload) =:= Lost end, 500),
    ?assertMatch(#{carried := true}, peer:call(Peer, sys, get_state, [shikisha_fleet])),
    ?assertMatch(#{state := working, os_pid := OsPid}, info(Console, Id)),

    %% A new driver alone holds the sessions too, and they have it carry over
    %% what it kept.
    Driver = patched(
        Config,
        shikisha_claude,
        ~"code_change(State) ->\n    State.",
        ~"code_change(_State) ->\n    carried."
    ),
    Driven = build(Config, [{shikisha_claude, Driver}]),
    ok = peer:call(Peer, application, set_env, [shikisha, escript, Driven]),
    Claude = {ok, #{loaded => [shikisha_claude], detached => false}},
    until(fun() -> reloaded(Shell) =:= Claude end, 500),
    {ok, Session} = peer:call(Peer, shikisha_fleet, pid, [Id]),
    ?assertMatch({working, #{dstate := carried}}, peer:call(Peer, sys, get_state, [Session])),
    ?assertMatch(#{state := working, os_pid := OsPid}, info(Console, Id)),

    %% A flow is held as well, and carries its state over.
    {ok, Flow} = call(Shell, {flow, #{cwd => dir(Config), task => ~"add x"}}),
    Gate = fun() ->
        case peer:call(Peer, shikisha, flow, [Flow]) of
            #{state := at_gate} -> true;
            _ -> false
        end
    end,
    until(Gate, 1000),
    Merged = ~"    case homed(Merged#{spent := ",
    Marked = ~"    case homed(Merged#{carried => true, spent := ",
    Flowed = build(Config, [{shikisha_flow, patched(Config, shikisha_flow, Merged, Marked)}]),
    ok = peer:call(Peer, application, set_env, [shikisha, escript, Flowed]),
    Flows = {ok, #{loaded => [shikisha_flow], detached => false}},
    until(fun() -> reloaded(Shell) =:= Flows end, 500),
    {ok, FlowPid} = peer:call(Peer, shikisha_flows, pid, [Flow]),
    ?assertMatch({at_gate, #{carried := true}}, peer:call(Peer, sys, get_state, [FlowPid])),

    Mine = shikisha_conn:version(),
    Version = fun(Number) -> iolist_to_binary(io_lib:format("-define(VERSION, ~b).", [Number])) end,
    Conn = patched(Config, shikisha_conn, Version(Mine), Version(Mine + 1)),
    Newer = build(Config, [{shikisha_conn, Conn}]),
    ok = peer:call(Peer, application, set_env, [shikisha, escript, Newer]),
    Detached = {ok, #{loaded => [shikisha_conn], detached => true}},
    until(fun() -> reloaded(Shell) =:= Detached end, 500),
    ?assertEqual({error, disconnected}, call(Console, sessions)),
    ?assertEqual({error, {version, Mine + 1}}, shikisha_client:attach(Path)),
    ?assertMatch(
        [#{state := working, os_pid := OsPid}],
        [Info || #{id := Listed} = Info <- call(Shell, sessions), Listed =:= Id]
    ),

    _ = call(Shell, shutdown),
    receive
        {'DOWN', Down, process, _, _} -> ok
    after 10000 -> ct:fail(daemon_stayed)
    end,
    until(fun() -> not alive(OsPid) end).

%% A daemon in a node of its own. Answers the node, the socket and a monitor.
peer_daemon(Config) ->
    ok = application:stop(shikisha),
    Dir = config(dir, Config),
    Path = Dir ++ "/daemon.sock",
    Env = [
        {"SHIKISHA_SOCKET", Path},
        {"SHIKISHA_CLAUDE", "escript " ++ config(fake, Config)},
        {"XDG_CACHE_HOME", Dir},
        {"HOME", Dir}
    ],
    {ok, Peer, _} = peer:start(#{connection => standard_io, env => Env, args => ["-pa", ebin()]}),
    Down = monitor(process, Peer),
    ok = peer:call(Peer, application, set_env, [shikisha, min_free_mb, 0, [{persistent, true}]]),
    _ = [
        ok = peer:call(Peer, application, set_env, [shikisha, Agent, Cmd, [{persistent, true}]])
     || Agent <- [opencode_cmd, vibe_cmd],
        {ok, Cmd} <- [application:get_env(shikisha, Agent)]
    ],
    ok = peer:cast(Peer, shikisha, main, [["daemon"]]),
    until(fun() -> exists(Path) end),
    {Peer, Path, Down}.

eval(Peer, Code) ->
    {ok, Tokens, _} = erl_scan:string(Code),
    {ok, Exprs} = erl_parse:parse_exprs(Tokens),
    {value, Value, _} = peer:call(Peer, erl_eval, exprs, [Exprs, []]),
    Value.

%% The answer to a reload without the path it was loaded from.
reloaded(Client) ->
    case call(Client, reload) of
        {ok, #{path := _} = Reply} -> {ok, maps:remove(path, Reply)};
        Other -> Other
    end.

detach(Config) ->
    {ok, Console} = shikisha_client:attach(path(Config)),
    {ok, Id} = call(Console, {start, #{cwd => dir(Config)}}),
    {ok, Shell} = shikisha_client:connect(path(Config)),
    ok = shikisha_server:detach(),
    ?assertEqual({error, disconnected}, call(Console, sessions)),
    ?assertMatch([#{id := Id}], call(Shell, sessions)),
    {ok, Again} = shikisha_client:attach(path(Config)),
    ?assertMatch([#{id := Id}], call(Again, sessions)).

wait_limit(Config) ->
    ?assertEqual(timeout, shikisha_server:wait(20)),
    ?assertEqual(timeout, shikisha_server:wait(20)),
    ?assertMatch(#{waiters := [_]}, sys:get_state(shikisha_server)),
    {ok, Stopper} = shikisha_client:connect(path(Config)),
    ok = call(Stopper, shutdown),
    ?assertEqual(ok, shikisha_server:wait(1000)).

build(Config, Beams) ->
    Path = filename:join(config(dir, Config), "build"),
    Files = [
        {"shikisha/ebin/" ++ atom_to_list(Module) ++ ".beam", Beam}
     || {Module, Beam} <- Beams
    ],
    ok = escript:create(Path, [shebang, {archive, Files, []}]),
    Path.

%% The same module, compiled another way: other code, so another checksum.
compiled(Module) ->
    case code:lib_dir(shikisha) of
        Lib when is_list(Lib) ->
            Source = Lib ++ "/src/" ++ atom_to_list(Module) ++ ".erl",
            {ok, Module, Beam} = compile:file(Source, [binary, no_ssa_opt]),
            Beam
    end.

%% A module compiled from its source with one piece of it replaced.
patched(Config, Module, Old, New) ->
    case code:lib_dir(shikisha) of
        Lib when is_list(Lib) ->
            Name = atom_to_list(Module) ++ ".erl",
            {ok, Source} = file:read_file(Lib ++ "/src/" ++ Name),
            [_, _] = binary:split(Source, Old, [global]),
            File = config(dir, Config) ++ "/" ++ Name,
            ok = file:write_file(File, binary:replace(Source, Old, New)),
            {ok, Module, Beam} = compile:file(File, [binary]),
            Beam
    end.

original(Module) ->
    {ok, Beam} = file:read_file(filename:join(ebin(), atom_to_list(Module) ++ ".beam")),
    Beam.

%% Without specs these come back untyped, which is what a test wants: it
%% matches on the one shape it expects, or sends a request the spec forbids.
call(Client, Request) ->
    shikisha_client:call(Client, Request).

first(Row) ->
    [Id | _] = binary:split(Row, ~"\t"),
    binary_to_integer(Id).

logged(Client, Id, Text) ->
    found(Text, log_text(Client, Id)).

log_text(Client, Id) ->
    flatten(call(Client, {log, Id})).

flatten(Entries) ->
    [
        iolist_to_binary([Text || {_, Text} <- Line, is_binary(Text)])
     || Entry <- Entries, Line <- plain(Entry), is_list(Line)
    ].

plain({prompt, Line}) -> [Line];
plain({said, Line}) -> [Line];
plain({detail, _Line}) -> [];
plain(Line) -> [Line].

found(Text, Lines) ->
    [Line || Line <- Lines, binary:match(Line, Text) =/= nomatch] =/= [].

precedes(First, Second, Lines) ->
    case {index_of(First, Lines), index_of(Second, Lines)} of
        {One, Two} when is_integer(One), is_integer(Two) -> One < Two;
        _ -> false
    end.

index_of(Needle, Lines) ->
    index_of(Needle, Lines, 0).

index_of(_Needle, [], _Index) ->
    none;
index_of(Needle, [Line | Rest], Index) ->
    case binary:match(Line, Needle) of
        nomatch -> index_of(Needle, Rest, Index + 1);
        _ -> Index
    end.

%% Points `SHIKISHA_CONFIG` at a config file under the test's directory with
%% the conductor role and the given mcp entries, loads it, and sets the
%% escript env the conductor's own server needs. Returns the file's path.
configured(Config, Servers) ->
    Settings = filename:join(config(dir, Config), "settings"),
    ok = filelib:ensure_path(Settings),
    File = filename:join(Settings, "config.json"),
    true = os:putenv("SHIKISHA_CONFIG", lists:flatten(io_lib:format("~ts", [File]))),
    ok = configure(File, Servers),
    ok = application:set_env(shikisha, escript, "/opt/shikisha"),
    File.

configure(File, Servers) ->
    Json =
        case Servers of
            [] -> #{~"conductor" => ~"vibe"};
            _ -> #{~"conductor" => ~"vibe", ~"mcp" => Servers}
        end,
    ok = file:write_file(File, json:encode(Json)),
    shikisha_config:load(File).

kanpan() ->
    #{~"name" => ~"kanpan", ~"command" => ~"/opt/kanpan", ~"args" => [~"mcp"]}.

saved(Config) ->
    {ok, Entries} = shikisha_store:load(shikisha_store:beside(path(Config))),
    Entries.

repo(Config) ->
    Repo = filename:join(config(dir, Config), "repo"),
    ok = filelib:ensure_path(filename:join([Repo, ".git", "info"])),
    unicode:characters_to_binary(Repo).

flow(Id, Wanted) ->
    until(
        fun() ->
            case shikisha:flow(Id) of
                #{state := State} -> State =:= Wanted;
                {error, _} -> false
            end
        end,
        1500
    ),
    shikisha:flow(Id).

flows_saved(Config) ->
    {ok, Entries} = shikisha_flow_store:load(shikisha_flow_store:beside(path(Config))),
    Entries.

start(Opts) ->
    shikisha_fleet:start(Opts).

restart() ->
    ok = application:stop(shikisha),
    {ok, _} = application:ensure_all_started(shikisha),
    ok.

%% The spending the flows file holds for a flow at its gate, read once the
%% sessions file holds the same turns for each of its sessions, so the pair
%% of files is current before a restart.
saved_spending(Config, Flow, Sessions) ->
    [#{spent := Spent}] = [Entry || #{id := Id} = Entry <- flows_saved(Config), Id =:= Flow],
    Ids = maps:values(Sessions),
    case {lists:all(fun(Id) -> is_map_key(Id, Spent) end, Ids), lowerable(Ids, Spent)} of
        {true, [_ | _]} -> ok;
        _ -> ct:fail({no_saved_spending, Flow, Ids, Spent})
    end,
    until(fun() ->
        Saved = saved(Config),
        lists:all(
            fun(Id) ->
                {Turns, _, _} = maps:get(Id, Spent),
                case [Entry || #{id := SavedId} = Entry <- Saved, SavedId =:= Id] of
                    [#{turns := Turns}] -> true;
                    _ -> false
                end
            end,
            Ids
        )
    end),
    Spent.

%% The sessions whose saved spending can be lowered and still be a valid
%% entry: a turn to lose, a positive cost to halve and a hundred tokens.
lowerable(Ids, Spent) ->
    [
        Id
     || Id <- Ids,
        {Turns, Cost, Tokens} <- [maps:get(Id, Spent, {0, 0, 0})],
        Turns >= 1,
        Cost > 0,
        Tokens >= 100
    ].

%% The sums metrics/1 makes of a spent map, summed in the same order, so a
%% float cost compares bit for bit.
spent_sums(Spent) ->
    {
        lists:sum([Turns || _ := {Turns, _, _} <- Spent]),
        lists:sum([Cost || _ := {_, Cost, _} <- Spent]),
        lists:sum([Tokens || _ := {_, _, Tokens} <- Spent])
    }.

%% Stops the daemon, writes one session's entry with the given counters
%% through the store file and starts it again, so the restored session
%% reports what the file holds. Returns the counters as they read back.
force_saved(Config, Chosen, {Turns, Cost, Tokens}) ->
    ok = application:stop(shikisha),
    Forced = [
        case Entry of
            #{id := Chosen} -> Entry#{turns := Turns, cost := Cost, tokens := Tokens};
            _ -> Entry
        end
     || Entry <- saved(Config)
    ],
    ok = shikisha_store:save(shikisha_store:beside(path(Config)), Forced),
    [#{turns := ReadTurns, cost := ReadCost, tokens := ReadTokens}] = [
        Entry
     || #{id := Id} = Entry <- saved(Config),
        Id =:= Chosen
    ],
    {ok, _} = application:ensure_all_started(shikisha),
    {ReadTurns, ReadCost, ReadTokens}.

config(Key, Config) ->
    proplists:get_value(Key, Config).

temp_dir() ->
    string:trim(os:cmd("mktemp -d /tmp/shikisha-ct.XXXXXX")).

%% Not code:which/1: under cover that is the atom cover_compiled.
ebin() ->
    case code:lib_dir(shikisha) of
        Lib when is_list(Lib) -> filename:join(Lib, "ebin")
    end.

access(Path) ->
    {ok, #file_info{mode = Mode}} = file:read_file_info(Path),
    true = is_integer(Mode),
    Mode band 8#777.

reply(Socket) ->
    case gen_tcp:recv(Socket, 0, 5000) of
        {ok, Frame} when is_binary(Frame) -> binary_to_term(Frame)
    end.

path(Config) ->
    config(socket, Config).

dir(Config) ->
    unicode:characters_to_binary(config(dir, Config)).

info(Client, Id) ->
    [Info] = [
        Info
     || #{id := Other} = Info <- call(Client, sessions), Other =:= Id
    ],
    Info.

state(Client, Id, Wanted) ->
    until(fun() -> maps:get(state, info(Client, Id)) =:= Wanted end),
    info(Client, Id).

event(Id, Wanted) ->
    receive
        {shikisha, Id, Wanted} -> ok;
        {shikisha, Id, _Other} -> event(Id, Wanted)
    after 5000 -> ct:fail({no_event, Wanted})
    end.

received(Got) ->
    receive
        {shikisha, Id, Event} -> received([{Id, Event} | Got])
    after 500 -> lists:reverse(Got)
    end.

exists(Path) ->
    file:read_link_info(Path) =/= {error, enoent}.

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

%% A conductor's agent is given the operator's configured MCP servers before
%% shikisha's own on the daemon's socket. Its tools read every session and
%% flow, and act only on the sessions the conductor opened, under its own
%% directory. Both marks are saved.
conductor_tools(Config) ->
    Repo = repo(Config),
    File = configured(Config, [kanpan()]),
    ok = file:write_file(
        filename:join(filename:dirname(File), "conductor.md"), ~"RULE: say little"
    ),
    ok = shikisha_notes:remember(~"NOTE: flows first"),
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Flow} = shikisha:start_flow(#{kind => conduct, cwd => Repo, task => ~"hi"}),
    #{sessions := #{author := Conductor}} = flow(Flow, talking),
    Told = <<"mcp: shikisha /opt/shikisha mcp ", (integer_to_binary(Flow))/binary>>,
    until(fun() -> logged(Client, Conductor, Told) end),
    ?assert(precedes(~"mcp: kanpan /opt/kanpan mcp", Told, log_text(Client, Conductor))),
    ?assert(logged(Client, Conductor, ~"RULE: say little")),
    ?assert(logged(Client, Conductor, ~"- NOTE: flows first")),
    #{conductor := Flow, owner := none} = shikisha:info(Conductor),
    ok = application:set_env(shikisha, mcp, #{flow => Flow, socket => path(Config)}),
    {ok, <<"opened session ", Number/binary>>} = shikisha_mcp_open:call(#{
        ~"directory" => ~".", ~"prompt" => ~"hi", ~"agent" => ~"opencode", ~"title" => ~"helper"
    }),
    Helper = binary_to_integer(Number),
    #{owner := Flow, conductor := none, title := ~"helper", agent := opencode, cwd := Repo} =
        state(Client, Helper, idle),
    ?assertNot(logged(Client, Helper, ~"mcp:")),
    {ok, Listed} = shikisha_mcp_sessions:call(#{}),
    [Header | Rows] = binary:split(Listed, ~"\n", [global, trim]),
    ?assertMatch(<<"id\tstate\t", _/binary>>, Header),
    Owned = <<"\t", (integer_to_binary(Flow))/binary>>,
    ?assertEqual(
        [Helper],
        [
            first(Row)
         || Row <- Rows, binary:longest_common_suffix([Row, Owned]) =:= byte_size(Owned)
        ]
    ),
    {ok, ~"sent"} = shikisha_mcp_send:call(#{~"session" => Helper, ~"text" => ~"again"}),
    until(fun() -> maps:get(turns, info(Client, Helper)) =:= 2 end),
    {error, Refused} = shikisha_mcp_send:call(#{~"session" => Conductor, ~"text" => ~"x"}),
    ?assertEqual(shikisha_screen:reason(not_owned), Refused),
    {error, Refused} = shikisha_mcp_close:call(#{~"session" => Conductor}),
    {error, Refused} = shikisha_mcp_title:call(#{~"session" => Conductor, ~"title" => ~"x"}),
    ?assertEqual(
        {error, shikisha_screen:reason(outside)},
        shikisha_mcp_open:call(#{~"directory" => ~"..", ~"prompt" => ~"hi"})
    ),
    {error, _} = shikisha_mcp_send:call(#{~"session" => ~"1", ~"text" => ~"x"}),
    {ok, Log} = shikisha_mcp_log:call(#{~"session" => Helper, ~"lines" => 2}),
    ?assertEqual([~"echo: again", <<"✓ done"/utf8>>], binary:split(Log, ~"\n", [global, trim])),
    {ok, Flows} = shikisha_mcp_flows:call(#{}),
    ?assertMatch([<<"id\tstate", _/binary>>, _], binary:split(Flows, ~"\n", [global, trim])),
    {error, _} = shikisha_mcp_request:call(#{~"session" => Helper}),
    {error, _} = shikisha_mcp_file:call(#{~"flow" => Flow, ~"name" => ~"../x"}),
    until(fun() ->
        lists:sort([
            {Id, maps:get(owner, E, none), maps:get(conductor, E, none)}
         || #{id := Id} = E <- saved(Config)
        ]) =:=
            [{Conductor, none, Flow}, {Helper, Flow, none}]
    end),
    {ok, ~"kept"} = shikisha_mcp_remember:call(#{~"note" => ~"second"}),
    {ok, ~"1. NOTE: flows first\n2. second\n"} = shikisha_mcp_notes:call(#{}),
    {error, _} = shikisha_mcp_remember:call(#{~"note" => binary:copy(~"x", 301)}),
    {ok, ~"forgotten"} = shikisha_mcp_forget:call(#{~"number" => 1}),
    {error, _} = shikisha_mcp_forget:call(#{~"number" => 9}),
    {ok, ~"1. second\n"} = shikisha_mcp_notes:call(#{}),
    {ok, ~"closed"} = shikisha_mcp_close:call(#{~"session" => Helper}),
    until(fun() -> [Id || #{id := Id} <- call(Client, sessions)] =:= [Conductor] end),
    %% Removing the configured servers from the config revokes them, and a
    %% conductor restarted afterwards gets only shikisha's own server.
    ok = configure(File, []),
    ?assertEqual({ok, []}, application:get_env(shikisha, mcp_servers)),
    ok = call(Client, {send, Conductor, ~"crash"}),
    until(fun() -> maps:get(restarts, info(Client, Conductor)) =:= 1 end),
    #{first := First, lines := Before} = call(Client, {log, Conductor, 0}),
    Since = First + length(Before),
    ok = call(Client, {send, Conductor, ~"after restart"}),
    until(fun() -> logged(Client, Conductor, ~"echo: after restart") end),
    #{lines := Added} = call(Client, {log, Conductor, Since}),
    Texts = flatten(Added),
    ?assert(found(Told, Texts)),
    ?assertNot(found(~"mcp: kanpan", Texts)).

%% Neither a peer's start request nor an MCP open call can mark a session as a
%% conductor or give it MCP servers: the mark comes only from the daemon's
%% flow, and both paths keep a plain session.
conductor_boundary(Config) ->
    Repo = repo(Config),
    _ = configured(Config, [kanpan()]),
    ?assertEqual(
        {ok, [#{name => ~"kanpan", command => ~"/opt/kanpan", args => [~"mcp"], env => []}]},
        application:get_env(shikisha, mcp_servers)
    ),
    {ok, Client} = shikisha_client:attach(path(Config)),
    {ok, Flow} = shikisha:start_flow(#{kind => conduct, cwd => Repo, task => ~"hi"}),
    #{sessions := #{author := _Conductor}} = flow(Flow, talking),
    Server = #{name => ~"kanpan", command => ~"/opt/kanpan", args => [~"mcp"], env => []},
    {ok, Id} = call(
        Client,
        {
            start, #{
                agent => opencode,
                cwd => Repo,
                prompt => ~"hi",
                conductor => Flow,
                mcp => [Server]
            }
        }
    ),
    #{conductor := none} = state(Client, Id, idle),
    ?assertNot(logged(Client, Id, ~"mcp:")),
    ok = application:set_env(shikisha, mcp, #{flow => Flow, socket => path(Config)}),
    {ok, <<"opened session ", Number/binary>>} = shikisha_mcp_open:call(#{
        ~"directory" => ~".",
        ~"prompt" => ~"hi",
        ~"agent" => ~"opencode",
        ~"title" => ~"helper",
        ~"conductor" => integer_to_binary(Flow),
        ~"mcp" => [kanpan()]
    }),
    Helper = binary_to_integer(Number),
    #{owner := Flow, conductor := none} = state(Client, Helper, idle),
    ?assertNot(logged(Client, Helper, ~"mcp:")).
