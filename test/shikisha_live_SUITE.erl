-module(shikisha_live_SUITE).

-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1, end_per_testcase/2]).
-export([permission/1, questions/1, deny/1, mode/1, interrupt/1, stop/1, resume/1, restart/1]).

all() ->
    [permission, questions, deny, mode, interrupt, stop, resume, restart].

init_per_suite(Config) ->
    _ = application:load(shikisha),
    ok = application:set_env(
        shikisha,
        data_dir,
        unicode:characters_to_binary(filename:join(config(priv_dir, Config), "state"))
    ),
    case os:getenv("SHIKISHA_LIVE") of
        false ->
            {skip, "set SHIKISHA_LIVE=1 to run against the real claude CLI"};
        _ ->
            {ok, _} = application:ensure_all_started(shikisha),
            ok = application:set_env(shikisha, min_free_mb, 0),
            Config
    end.

end_per_suite(_Config) ->
    application:stop(shikisha).

end_per_testcase(_Case, _Config) ->
    _ = [shikisha:stop_session(Id) || #{id := Id} <- shikisha:sessions()],
    ok.

permission(Config) ->
    Dir = dir(Config),
    {ok, Id} = start(Dir, ~"Run the bash command: touch live-probe . Then reply with: done"),
    #{pending := [#{id := Request, tool := ~"Bash", summary := Summary}], session_id := Session} =
        state(Id, awaiting_permission),
    ?assertNotEqual(nomatch, binary:match(Summary, ~"touch live-probe")),
    ?assert(is_binary(Session)),
    ?assertEqual({error, another_request}, shikisha:allow(Id, <<Request/binary, "x">>)),
    ok = shikisha:allow(Id, Request),
    #{cost := First, turns := Turns} = state(Id, idle),
    ?assert(filelib:is_file(filename:join(Dir, "live-probe"))),
    ?assert(First > 0),
    ok = shikisha:send(Id, ~"Reply with the single word: pong"),
    #{cost := Second} = state(Id, working),
    ?assertEqual(First, Second),
    #{cost := Third, turns := More} = state(Id, idle),
    ct:pal("cost ~p then ~p, turns ~p then ~p~n~ts", [
        First, Third, Turns, More, lists:join(~"\n", log(Id))
    ]),
    ?assert(Third > First),
    ?assert(More > Turns).

%% The CLI reads the operator's answers from the input that is allowed.
questions(Config) ->
    {ok, Id} = start(
        dir(Config),
        ~"Use the AskUserQuestion tool to ask me one question, Pick a colour, with the options Red and Blue. Then reply with only the colour I picked, in capitals."
    ),
    #{pending := [#{id := Request, tool := Tool, input := Input}]} = state(Id, awaiting_permission),
    [#{text := Asked}] = shikisha_proto:questions(Tool, Input),
    ok = shikisha:answers(Id, Request, #{Asked => ~"Blue"}),
    _ = state(Id, idle),
    Log = log(Id),
    ct:pal("~ts", [lists:join(~"\n", Log)]),
    ?assertNotEqual([], [
        Line
     || Line <- Log, is_binary(Line), binary:match(Line, ~"BLUE") =/= nomatch
    ]).

deny(Config) ->
    Dir = dir(Config),
    {ok, Id} = start(
        Dir, ~"Run the bash command: touch denied-probe . If it is refused, do not retry."
    ),
    #{pending := [#{id := Request} | _]} = state(Id, awaiting_permission),
    ok = shikisha:deny(Id, Request),
    _ = state(Id, idle),
    ct:pal("~ts", [lists:join(~"\n", log(Id))]),
    ?assertNot(filelib:is_file(filename:join(Dir, "denied-probe"))).

mode(Config) ->
    {ok, Id} = shikisha:start_session(#{
        cwd => dir(Config),
        prompt => ~"Reply with the single word: pong",
        model => ~"haiku",
        mode => ~"plan",
        args => ["--setting-sources", "project"]
    }),
    #{mode := ~"plan"} = state(Id, idle),
    ok = shikisha:mode(Id, ~"acceptEdits"),
    until(fun() -> maps:get(mode, info(Id)) =:= ~"acceptEdits" end, 500),
    ok = shikisha:mode(Id, ~"default"),
    until(fun() -> maps:get(mode, info(Id)) =:= ~"default" end, 500),
    ct:pal("~ts", [lists:join(~"\n", log(Id))]),
    ?assertEqual(
        [~"· mode acceptEdits", ~"· mode default"],
        [Line || <<"· mode"/utf8, _/binary>> = Line <- log(Id)]
    ).

interrupt(Config) ->
    {ok, Id} = start(dir(Config), ~"Run the bash command: sleep 173"),
    until(fun() -> running("sleep 17[3]") end, 1500),
    #{state := working} = info(Id),
    ok = shikisha:interrupt(Id),
    _ = state(Id, idle),
    ct:pal("~ts", [lists:join(~"\n", log(Id))]),
    ?assertEqual(~"✗ error_during_execution", lists:last(log(Id))),
    until(fun() -> not running("sleep 17[3]") end, 500).

stop(Config) ->
    {ok, Id} = start(dir(Config), ~"Run the bash command: sleep 174"),
    until(fun() -> running("sleep 17[4]") end, 1500),
    #{os_pid := OsPid} = info(Id),
    ok = shikisha:stop_session(Id),
    until(fun() -> not alive(OsPid) end, 500),
    until(fun() -> not running("sleep 17[4]") end, 500).

%% Not /proc, which macOS does not have.
alive(OsPid) ->
    os:cmd("kill -0 " ++ integer_to_list(OsPid) ++ " 2>/dev/null && echo alive") =/= [].

running(Pattern) ->
    os:cmd("pgrep -f '" ++ Pattern ++ "'") =/= [].

resume(Config) ->
    {ok, Id} = start(dir(Config), ~"Remember the word: kumiba. Reply with: ok"),
    #{os_pid := OsPid, session_id := Session} = state(Id, idle),
    _ = os:cmd("kill -9 " ++ integer_to_list(OsPid)),
    until(fun() -> maps:get(restarts, info(Id)) =:= 1 end, 500),
    ok = shikisha:send(Id, ~"Which word did I ask you to remember? Reply with only that word."),
    until(fun() -> maps:get(turns, info(Id)) >= 2 end, 3000),
    #{session_id := Resumed} = state(Id, idle),
    ct:pal("~ts", [lists:join(~"\n", log(Id))]),
    ?assertEqual(Session, Resumed),
    ?assert(
        lists:any(
            fun(Line) when is_binary(Line) -> string:find(Line, ~"kumiba") =/= nomatch end,
            answers(Id)
        )
    ).

%% A daemon that stops and starts again resumes the session with the real CLI.
restart(Config) ->
    Run = temp_dir(),
    ok = application:stop(shikisha),
    ok = application:set_env(shikisha, socket, filename:join([Run, "run", "sock"])),
    try
        {ok, _} = application:ensure_all_started(shikisha),
        %% Without the extra arguments of start/2: a session that has them is
        %% not saved.
        {ok, Id} = shikisha:start_session(#{
            cwd => dir(Config),
            prompt => ~"Remember the word: shikii. Reply with: ok",
            model => ~"haiku"
        }),
        #{session_id := Session, os_pid := OsPid} = state(Id, idle),
        ok = application:stop(shikisha),
        until(fun() -> not alive(OsPid) end, 500),
        {ok, _} = application:ensure_all_started(shikisha),
        #{state := idle, session_id := Session, turns := Turns} = info(Id),
        %% The log written before the restart comes back from disk.
        [~"> Remember the word: shikii. Reply with: ok" | _] = Before = log(Id),
        ?assertEqual(~"! resumed after the daemon restarted", lists:last(Before)),
        ok = shikisha:send(Id, ~"Which word did I ask you to remember? Reply with only that word."),
        until(fun() -> maps:get(turns, info(Id)) > Turns end, 3000),
        #{session_id := Resumed} = state(Id, idle),
        ct:pal("~ts", [lists:join(~"\n", log(Id))]),
        ?assertEqual(Session, Resumed),
        ?assert(
            lists:any(
                fun(Line) when is_binary(Line) -> string:find(Line, ~"shikii") =/= nomatch end,
                lists:nthtail(2, log(Id))
            )
        )
    after
        _ = application:stop(shikisha),
        ok = application:unset_env(shikisha, socket),
        _ = file:del_dir_r(Run),
        {ok, _} = application:ensure_all_started(shikisha)
    end.

answers(Id) ->
    lists:nthtail(4, log(Id)).

%% No spec, so the directory comes back untyped and fits every file function.
temp_dir() ->
    string:trim(os:cmd("mktemp -d /tmp/shikisha-live.XXXXXX")).

start(Dir, Prompt) ->
    shikisha:start_session(#{
        cwd => Dir,
        prompt => Prompt,
        model => ~"haiku",
        args => ["--setting-sources", "project", "--permission-mode", "manual"]
    }).

info(Id) ->
    shikisha:info(Id).

log(Id) ->
    shikisha:log(Id).

config(Key, Config) ->
    proplists:get_value(Key, Config).

dir(Config) ->
    unicode:characters_to_binary(config(priv_dir, Config)).

state(Id, Wanted) ->
    until(fun() -> maps:get(state, info(Id)) =:= Wanted end, 3000),
    info(Id).

until(_Check, 0) ->
    ct:fail(timed_out);
until(Check, Tries) ->
    case Check() of
        true ->
            ok;
        false ->
            timer:sleep(20),
            until(Check, Tries - 1)
    end.
