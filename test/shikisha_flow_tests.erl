-module(shikisha_flow_tests).

-include_lib("eunit/include/eunit.hrl").

verdict_test_() ->
    [
        ?_assertEqual(accept, shikisha_flow:verdict(~"ok\n\nVERDICT: ACCEPT\n")),
        ?_assertEqual(revise, shikisha_flow:verdict(~"bad\r\nVERDICT: REVISE\r\n\r\n")),
        ?_assertEqual(accept, shikisha_flow:verdict(~"  VERDICT: ACCEPT  ")),
        ?_assertEqual(none, shikisha_flow:verdict(~"VERDICT: ACCEPT\nmore")),
        ?_assertEqual(none, shikisha_flow:verdict(~"**VERDICT: ACCEPT**")),
        ?_assertEqual(none, shikisha_flow:verdict(~"verdict: accept")),
        ?_assertEqual(none, shikisha_flow:verdict(<<>>))
    ].

roles_test_() ->
    {setup, fun() -> application:load(shikisha) end, fun(_) -> ok end, [
        ?_assertEqual({ok, opencode, vibe}, shikisha_flow:roles(#{})),
        ?_assertEqual(
            {ok, vibe, opencode}, shikisha_flow:roles(#{author => vibe, reviewer => ~"opencode"})
        ),
        ?_assertEqual({ok, claude, vibe}, shikisha_flow:roles(#{author => claude})),
        ?_assertEqual({error, same_family}, shikisha_flow:roles(#{reviewer => opencode})),
        ?_assertEqual({error, invalid_agent}, shikisha_flow:roles(#{author => ~"gpt"})),
        ?_assertEqual({error, invalid_agent}, shikisha_flow:roles(#{reviewer => 42}))
    ]}.

families_test() ->
    _ = application:load(shikisha),
    ok = application:set_env(shikisha, flow_families, #{opencode => ~"mistral"}),
    try
        ?assertEqual({error, same_family}, shikisha_flow:roles(#{}))
    after
        application:unset_env(shikisha, flow_families)
    end.

mode_test_() ->
    [
        ?_assertEqual(~"ask", shikisha_flow:mode(vibe)),
        ?_assertEqual(~"default", shikisha_flow:mode(claude)),
        ?_assertEqual(none, shikisha_flow:mode(opencode))
    ].

%% Every prompt names the file to write on its last line.
prompt_test_() ->
    Prompts = [
        {author, ~"task", ~"/d/plan-1.md"},
        {reviewer, ~"task", ~"/d/plan-1.md", ~"/d/review-1.md"},
        {revise, ~"/d/review-1.md", ~"/d/plan-2.md"},
        {back, ~"note", ~"/d/plan-2.md"},
        {build, ~"flow/x", ~"task", ~"/d/report-1.md"},
        {build_reviewer, ~"task", ~"/d/report-1.md", ~"/d/diff-1.md", ~"/d/review-1.md"},
        {fix, ~"/d/review-1.md", ~"/d/report-2.md"},
        {back_build, ~"note", ~"/d/report-2.md"},
        {ship, ~"flow/x", ~"/d/pr.md"},
        {missing, ~"/d/plan-1.md"},
        {no_verdict, ~"/d/review-1.md"}
    ],
    [
        ?_assertMatch(
            [_, <<"/d/", _/binary>>], binary:split(shikisha_flow:prompt(P), ~"Write to: ")
        )
     || P <- Prompts
    ].

read_test_() ->
    {setup, fun tmp/0, fun rm/1, fun(Dir) ->
        File = filename:join(Dir, "a.md"),
        ok = file:write_file(File, ~"text"),
        Link = filename:join(Dir, "link.md"),
        ok = file:make_symlink(File, Link),
        Big = filename:join(Dir, "big.md"),
        ok = file:write_file(Big, binary:copy(~"x", 1048577)),
        Bad = filename:join(Dir, "bad.md"),
        ok = file:write_file(Bad, <<255, 254>>),
        [
            ?_assertEqual({ok, ~"text"}, shikisha_flow_file:read(bin(File))),
            ?_assertEqual({error, not_regular}, shikisha_flow_file:read(bin(Link))),
            ?_assertEqual({error, not_regular}, shikisha_flow_file:read(bin(Dir))),
            ?_assertEqual({error, too_big}, shikisha_flow_file:read(bin(Big))),
            ?_assertEqual({error, not_text}, shikisha_flow_file:read(bin(Bad))),
            ?_assertEqual(
                {error, missing}, shikisha_flow_file:read(bin(filename:join(Dir, "none")))
            )
        ]
    end}.

%% A worktree's `.git` is a file naming its git directory, whose `commondir`
%% names the repository's own; the exclude file is there.
exclude_test_() ->
    {setup, fun tmp/0, fun rm/1, fun(Dir) ->
        Main = filename:join(Dir, "main"),
        Tree = filename:join(Dir, "tree"),
        GitDir = filename:join([Main, ".git", "worktrees", "tree"]),
        ok = filelib:ensure_path(GitDir),
        ok = filelib:ensure_path(filename:join(Tree, "sub")),
        ok = file:write_file(filename:join(Tree, ".git"), ["gitdir: ", GitDir, "\n"]),
        ok = file:write_file(filename:join(GitDir, "commondir"), "../..\n"),
        Exclude = filename:join([Main, ".git", "info", "exclude"]),
        Bare = filename:join(Dir, "bare"),
        ok = filelib:ensure_path(Bare),
        fun() ->
            ?assertEqual(ok, shikisha_flow_file:exclude(bin(filename:join(Tree, "sub")))),
            ?assertEqual({ok, ~".shikisha/\n"}, file:read_file(Exclude)),
            ?assertEqual(ok, shikisha_flow_file:exclude(bin(Tree))),
            ?assertEqual({ok, ~".shikisha/\n"}, file:read_file(Exclude)),
            ok = file:write_file(Exclude, ~"*.log"),
            ?assertEqual(ok, shikisha_flow_file:exclude(bin(Main))),
            ?assertEqual({ok, ~"*.log\n.shikisha/\n"}, file:read_file(Exclude))
        end
    end}.

dir_test() ->
    Dir = tmp(),
    try
        {ok, One} = shikisha_flow_file:dir(bin(Dir), 7),
        ?assert(filelib:is_dir(One)),
        ?assertMatch(<<_:15/binary, "-7">>, filename:basename(One)),
        ok = shikisha_flow_file:event(One, #{event => started}),
        {ok, Line} = file:read_file(filename:join(One, "events.jsonl")),
        ?assertMatch(#{~"event" := ~"started", ~"at" := At} when is_integer(At), json:decode(Line))
    after
        rm(Dir)
    end.

tmp() ->
    Dir = filename:join(
        filename:basedir(user_cache, "shikisha-tests"),
        integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_path(Dir),
    Dir.

rm(Dir) ->
    file:del_dir_r(Dir).

bin(Path) ->
    unicode:characters_to_binary(Path).
