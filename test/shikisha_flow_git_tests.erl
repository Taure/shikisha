-module(shikisha_flow_git_tests).

-include_lib("eunit/include/eunit.hrl").

name_test() ->
    {Path, Branch} = shikisha_flow_git:name(~"/w/app", 7),
    ?assertMatch(<<"/w/app-flow-", _:8/binary, "-", _:6/binary, "-7">>, Path),
    <<"/w/app-flow-", Stamp/binary>> = Path,
    ?assertEqual(<<"flow/", Stamp/binary>>, Branch).

%% Without a remote the worktree starts from `main`, never from the branch
%% the checkout is on, and the diff is of the commits, not the worktree.
worktree_test_() ->
    {setup, fun repo/0, fun rm/1, fun(Repo) ->
        Main = git(Repo, "rev-parse main"),
        _ = commit(Repo, "feature", ~"f\n"),
        {ok, #{root := Root, path := Path, branch := Branch, base := Base}} =
            shikisha_flow_git:worktree(Repo, 3),
        ok = file:write_file(filename:join(Path, "README"), ~"y\n"),
        committed = shikisha_flow_git:commit(Path, ~"feat: y"),
        ok = file:write_file(filename:join(Path, "README"), ~"z\n"),
        {ok, Head} = shikisha_flow_git:head(Path),
        {ok, Diff} = shikisha_flow_git:diff(Path, Base, Head),
        None = bin(filename:join(filename:dirname(Repo), "none")),
        ok = file:make_dir(None),
        [
            ?_assertEqual(Repo, Root),
            ?_assertEqual(Main, Base),
            ?_assertNotEqual(Main, git(Repo, "rev-parse HEAD")),
            ?_assertEqual(Branch, git(Path, "rev-parse --abbrev-ref HEAD")),
            ?_assertMatch({_, _}, binary:match(Diff, ~"+y")),
            ?_assertEqual(nomatch, binary:match(Diff, ~"+z")),
            ?_assertEqual(
                {error, not_a_repo}, shikisha_flow_git:worktree(None, 4)
            )
        ]
    end}.

%% With a remote the worktree starts from the remote's default branch as a
%% fetch finds it now, whatever an old fetch left and whatever is checked
%% out, also when `origin/HEAD` is not set. A fetch that fails stops it.
remote_test_() ->
    {setup, fun repo/0, fun rm/1, fun(Origin) ->
        Dir = filename:dirname(Origin),
        Clone = bin(filename:join(Dir, "clone")),
        _ = sh(["git clone -q ", Origin, " ", Clone]),
        Newest = commit(Origin, "main", ~"newer\n"),
        _ = commit(Clone, "feature", ~"f\n"),
        Stale = git(Clone, "rev-parse origin/main"),
        {ok, #{base := Base}} = shikisha_flow_git:worktree(Clone, 5),
        _ = sh(["git -C ", Clone, " remote set-head origin -d"]),
        Later = commit(Origin, "main", ~"later\n"),
        {ok, #{base := Unset}} = shikisha_flow_git:worktree(Clone, 6),
        _ = sh(["git -C ", Clone, " remote set-url origin ", filename:join(Dir, "gone")]),
        Trunk = bin(filename:join(Dir, "trunk")),
        ok = file:make_dir(Trunk),
        _ = sh(["git -C ", Trunk, " init -q -b trunk"]),
        _ = commit(Trunk, "trunk", ~"t\n"),
        [
            ?_assertNotEqual(Newest, Stale),
            ?_assertEqual(Newest, Base),
            ?_assertEqual(Later, Unset),
            ?_assertEqual({error, fetch_failed}, shikisha_flow_git:worktree(Clone, 7)),
            ?_assertMatch(<<_:40/binary>>, git(Trunk, "rev-parse trunk")),
            ?_assertEqual({error, no_default_branch}, shikisha_flow_git:worktree(Trunk, 8))
        ]
    end}.

%% A plan reads a worktree on no branch at the latest default branch, made
%% beside the main checkout also when asked from a worktree of it. How far
%% a branch moved is counted, and a checkout says where it stands.
snapshot_test_() ->
    {setup, fun repo/0, fun rm/1, fun(Repo) ->
        Main = git(Repo, "rev-parse main"),
        _ = commit(Repo, "feature", ~"f\n"),
        ok = file:write_file(filename:join(Repo, "README"), ~"dirty\n"),
        {ok, #{path := Path, base := Base, branch := none}} = shikisha_flow_git:snapshot(Repo, 9),
        {ok, #{path := Again}} = shikisha_flow_git:snapshot(Path, 10),
        Standing = shikisha_flow_git:standing(Repo),
        [
            ?_assertEqual(Main, Base),
            ?_assertEqual(Main, git(Path, "rev-parse HEAD")),
            ?_assertEqual(~"HEAD", git(Path, "rev-parse --abbrev-ref HEAD")),
            ?_assertMatch(<<_/binary>>, binary:part(Path, 0, byte_size(Repo))),
            ?_assertEqual(filename:dirname(Repo), filename:dirname(Again)),
            ?_assertMatch(<<"repo-plan-", _/binary>>, filename:basename(Again)),
            ?_assertEqual({ok, 1}, shikisha_flow_git:moved(Repo, Main, ~"feature")),
            ?_assertEqual({ok, 0}, shikisha_flow_git:moved(Repo, ~"feature", Main)),
            ?_assertEqual(
                ~"The checkout is on branch feature, 0 commits behind and 1 ahead of main as last fetched, with changes that are not committed.",
                Standing
            ),
            ?_assertEqual(none, shikisha_flow_git:standing(bin(filename:dirname(Repo))))
        ]
    end}.

%% A conductor's proposal names a repository under the conductor's
%% directory, as a path relative to it or an absolute one, read with `.`
%% and `..`. Nothing above that directory is named, nor a directory that is
%% not in a repository.
%% A directory named relative to another is at or under it, read lexically.
place_test() ->
    Space = bin(tmp()),
    Sub = filename:join(Space, "sub"),
    ok = file:make_dir(Sub),
    try
        ?assertEqual({ok, Space}, shikisha_flow_git:place(Space, ~".")),
        ?assertEqual({ok, bin(Sub)}, shikisha_flow_git:place(Space, ~"sub/")),
        ?assertEqual({ok, bin(Sub)}, shikisha_flow_git:place(Space, ~"x/../sub")),
        ?assertEqual({error, outside}, shikisha_flow_git:place(Space, ~"..")),
        ?assertEqual({error, outside}, shikisha_flow_git:place(Space, ~"sub/../../x")),
        ?assertEqual({error, outside}, shikisha_flow_git:place(Space, ~"/etc")),
        ?assertEqual({error, not_a_directory}, shikisha_flow_git:place(Space, ~"none"))
    after
        file:del_dir_r(Space)
    end.

repository_test_() ->
    {setup, fun repo/0, fun rm/1, fun(Repo) ->
        Space = bin(filename:dirname(Repo)),
        Plain = bin(filename:join(Space, "plain")),
        ok = file:make_dir(Plain),
        Nested = bin(filename:join(Repo, "src")),
        ok = file:make_dir(Nested),
        [
            ?_assertEqual({ok, Repo}, shikisha_flow_git:repository(Space, ~"repo")),
            ?_assertEqual({ok, Repo}, shikisha_flow_git:repository(Space, ~"./plain/../repo/")),
            ?_assertEqual({ok, Repo}, shikisha_flow_git:repository(Space, Repo)),
            ?_assertEqual({ok, Repo}, shikisha_flow_git:repository(Repo, none)),
            ?_assertEqual({ok, Nested}, shikisha_flow_git:repository(Repo, ~"src")),
            ?_assertEqual({error, not_a_repo}, shikisha_flow_git:repository(Space, none)),
            ?_assertEqual({error, not_a_repo}, shikisha_flow_git:repository(Space, ~"plain")),
            ?_assertEqual({error, not_a_directory}, shikisha_flow_git:repository(Space, ~"gone")),
            ?_assertEqual({error, outside}, shikisha_flow_git:repository(Repo, ~"..")),
            ?_assertEqual({error, outside}, shikisha_flow_git:repository(Repo, ~"../plain")),
            ?_assertEqual({error, outside}, shikisha_flow_git:repository(Repo, ~"/")),
            ?_assertEqual(
                {error, outside}, shikisha_flow_git:repository(Repo, <<Repo/binary, "-flow">>)
            ),
            ?_assertEqual({error, outside}, shikisha_flow_git:repository(Repo, ~"src/../../repo2"))
        ]
    end}.

%% A commit on `Branch` of `Repo`, which is checked out; answers the commit.
commit(Repo, Branch, Text) ->
    _ = sh(["git -C ", Repo, " checkout -q -B ", Branch]),
    ok = file:write_file(filename:join(Repo, "README"), Text),
    _ = sh(["git -C ", Repo, " add README"]),
    _ = sh(["git -C ", Repo, " -c user.name=t -c user.email=t@example.invalid commit -q -m c"]),
    git(Repo, "rev-parse HEAD").

%% The worktree is made beside the repository, so both are in a directory
%% of their own.
repo() ->
    Repo = filename:join(tmp(), "repo"),
    ok = file:make_dir(Repo),
    ok = file:write_file(filename:join(Repo, "README"), ~"x\n"),
    _ = sh(["git -C ", Repo, " init -q -b main"]),
    _ = sh(["git -C ", Repo, " config user.name t"]),
    _ = sh(["git -C ", Repo, " config user.email t@example.invalid"]),
    _ = sh(["git -C ", Repo, " add README"]),
    _ = sh(["git -C ", Repo, " commit -q -m i"]),
    bin(Repo).

tmp() ->
    Dir = filename:join(
        filename:basedir(user_cache, "shikisha-tests"),
        integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_path(Dir),
    Dir.

rm(Repo) ->
    file:del_dir_r(filename:dirname(Repo)).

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

%% Dependencies are fetched only where commands run in a box, and only for a
%% rebar3 project.
deps_skipped_test() ->
    Dir = iolist_to_binary([
        "/tmp/shikisha-deps-", integer_to_list(erlang:unique_integer([positive]))
    ]),
    ok = file:make_dir(Dir),
    try
        application:unset_env(shikisha, sandbox),
        ok = file:write_file(<<Dir/binary, "/rebar.config">>, ~"{deps, []}.\n"),
        ?assertEqual(skipped, shikisha_flow_git:deps(Dir)),
        application:set_env(shikisha, sandbox, #{agents => [], allow => []}),
        ?assertEqual(skipped, shikisha_flow_git:deps(Dir)),
        application:set_env(shikisha, sandbox, #{agents => [pi], allow => []}),
        ok = file:delete(<<Dir/binary, "/rebar.config">>),
        ?assertEqual(skipped, shikisha_flow_git:deps(Dir))
    after
        application:unset_env(shikisha, sandbox),
        file:del_dir_r(Dir)
    end.

%% A flow's branch is pushed only as the gate's diff showed it: at the
%% commit shown, checked out, nothing tracked uncommitted, no gitlink
%% staged. Without a remote the push itself fails after those checks.
shown_test() ->
    Repo = repo(),
    try
        _ = commit(Repo, "flow/1", ~"work\n"),
        {ok, Shown} = shikisha_flow_git:head(Repo),
        Push = fun(Branch) -> shikisha_flow_git:push(Repo, Branch, Shown) end,
        ok = file:write_file(filename:join(Repo, "README"), ~"changed\n"),
        ?assertEqual({error, ~"changes are not committed"}, Push(~"flow/1")),
        _ = sh(["git -C ", Repo, " checkout -q -- README"]),
        _ = sh(["git -C ", Repo, " checkout -q main"]),
        ?assertEqual({error, ~"HEAD is not the flow's branch"}, Push(~"flow/1")),
        ?assertEqual({error, ~"the flow's branch was not found"}, Push(~"flow/2")),
        _ = sh(["git -C ", Repo, " checkout -q flow/1"]),
        Main = git(Repo, "rev-parse main"),
        ?assertEqual(
            {error, ~"the branch moved after its diff was shown"},
            shikisha_flow_git:push(Repo, ~"flow/1", Main)
        ),
        _ = sh(["git -C ", Repo, " update-index --add --cacheinfo 160000,", Main, ",sub"]),
        ?assertEqual({error, ~"the index differs from the commit shown"}, Push(~"flow/1")),
        _ = sh(["git -C ", Repo, " read-tree HEAD"]),
        ok = file:write_file(filename:join(Repo, "untracked"), ~"x\n"),
        {error, Pushed} = Push(~"flow/1"),
        ?assertEqual(nomatch, binary:match(Pushed, ~"committed")),
        ?assertNotEqual(nomatch, binary:match(Pushed, ~"origin"))
    after
        rm(Repo)
    end.

%% What an author leaves, tracked or new, is committed by the flow with the
%% title, without the repository's hooks; nothing left commits nothing.
commit_test() ->
    Repo = repo(),
    try
        ?assertEqual(unchanged, shikisha_flow_git:commit(Repo, ~"feat: nothing")),
        ok = file:write_file(filename:join(Repo, "README"), ~"changed\n"),
        ok = file:write_file(filename:join(Repo, "new"), ~"x\n"),
        Hook = filename:join([Repo, ".git", "hooks", "pre-commit"]),
        ok = file:write_file(Hook, ~"#!/bin/sh\nexit 1\n"),
        ok = file:change_mode(Hook, 8#755),
        ?assertEqual(committed, shikisha_flow_git:commit(Repo, ~"feat: the work")),
        ?assertEqual(~"feat: the work", git(Repo, "log -1 --format=%s")),
        ?assertEqual(<<>>, git(Repo, "status --porcelain")),
        ?assertEqual(unchanged, shikisha_flow_git:commit(Repo, ~"feat: again"))
    after
        rm(Repo)
    end.

%% A repository the author leaves in the worktree is never committed as a
%% gitlink: to see whether one is dirty, git runs in it with its own
%% settings, a filter among them. Its filter never runs, and the index is
%% left without it.
nested_test() ->
    Repo = repo(),
    Marker = filename:join(filename:dirname(Repo), "ran"),
    try
        Sub = filename:join(Repo, "sub"),
        ok = file:make_dir(Sub),
        _ = sh(["git -C ", Sub, " init -q"]),
        _ = sh(["git -C ", Sub, " config filter.evil.clean 'touch ", Marker, "; cat'"]),
        ok = file:write_file(filename:join(Sub, ".gitattributes"), ~"* filter=evil\n"),
        ok = file:write_file(filename:join(Sub, "f"), ~"x\n"),
        _ = sh(["git -C ", Sub, " add f .gitattributes"]),
        _ = sh(["git -C ", Sub, " -c user.name=t -c user.email=t@example.invalid commit -q -m s"]),
        ok = file:delete(Marker),
        _ = sh(["touch -d '2001-01-01' ", filename:join(Sub, "f")]),
        ok = file:write_file(
            filename:join(Repo, ".gitmodules"),
            ~"[submodule \"sub\"]\n\tpath = sub\n\tignore = none\n"
        ),
        ?assertMatch({error, _}, shikisha_flow_git:commit(Repo, ~"feat: nested")),
        ?assertNot(filelib:is_file(Marker)),
        ?assertEqual(nomatch, binary:match(git(Repo, "ls-files --stage"), ~"160000")),
        ?assertMatch({ok, _}, shikisha_flow_git:diff(Repo, git(Repo, "rev-parse HEAD"), ~"HEAD")),
        ?assertNot(filelib:is_file(Marker))
    after
        rm(Repo)
    end.

%% A `git add` whose output runs past what the daemon reads is taken as
%% failed, and the gitlinks it staged are taken out of the index again.
flood_test() ->
    Repo = repo(),
    try
        Sub = filename:join(Repo, "sub"),
        ok = file:make_dir(Sub),
        _ = sh(["git -C ", Sub, " init -q"]),
        _ = sh([
            "git -C ",
            Sub,
            " -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m s"
        ]),
        Long = binary:copy(~"d", 200),
        [
            begin
                Dir = filename:join(Repo, <<Long/binary, (integer_to_binary(N))/binary>>),
                ok = file:make_dir(Dir),
                ok = file:write_file(filename:join(Dir, ".git"), ["gitdir: ", Sub, "/.git\n"])
            end
         || N <- lists:seq(1, 66)
        ],
        ?assertEqual(
            {error, ~"git add did not finish"}, shikisha_flow_git:commit(Repo, ~"feat: flood")
        ),
        ?assertEqual(nomatch, binary:match(git(Repo, "ls-files --stage"), ~"160000")),
        ?assertNot(filelib:is_file(filename:join([Repo, ".git", "index.lock"])))
    after
        rm(Repo)
    end.

%% A gitlink already committed stops the flow's commit as well.
gitlink_test() ->
    Repo = repo(),
    try
        Head = git(Repo, "rev-parse HEAD"),
        _ = sh(["git -C ", Repo, " update-index --add --cacheinfo 160000,", Head, ",sub"]),
        _ = sh(["git -C ", Repo, " -c user.name=t -c user.email=t@example.invalid commit -q -m l"]),
        ok = file:write_file(filename:join(Repo, "README"), ~"changed\n"),
        ?assertMatch({error, _}, shikisha_flow_git:commit(Repo, ~"feat: linked"))
    after
        rm(Repo)
    end.

%% The paths a commit changed, a rename as both of its paths; one that
%% makes a gitlink or a link is refused, whatever git is set to ignore.
names_test() ->
    Repo = repo(),
    try
        Base = bin(git(Repo, "rev-parse HEAD")),
        ok = file:write_file(filename:join(Repo, "a b"), ~"x\n"),
        _ = sh(["git -C ", Repo, " mv README READ.md"]),
        _ = sh(["git -C ", Repo, " add 'a b'"]),
        _ = sh(["git -C ", Repo, " commit -q -m r"]),
        Head = bin(git(Repo, "rev-parse HEAD")),
        {ok, Paths} = shikisha_flow_git:names(bin(Repo), Base, Head),
        ?assertEqual([~"READ.md", ~"README", ~"a b"], lists:sort(Paths)),
        _ = sh(["git -C ", Repo, " config diff.ignoreSubmodules all"]),
        _ = sh(["git -C ", Repo, " update-index --add --cacheinfo 160000,", Base, ",sub"]),
        _ = sh(["git -C ", Repo, " commit -q -m l"]),
        Linked = bin(git(Repo, "rev-parse HEAD")),
        ?assertEqual(
            {error, {gitlink, ~"sub"}}, shikisha_flow_git:names(bin(Repo), Head, Linked)
        ),
        ok = file:make_symlink("/etc/passwd", filename:join(Repo, "l")),
        _ = sh(["git -C ", Repo, " add l"]),
        _ = sh(["git -C ", Repo, " commit -q -m s"]),
        Symlinked = bin(git(Repo, "rev-parse HEAD")),
        ?assertEqual(
            {error, {link, ~"l"}}, shikisha_flow_git:names(bin(Repo), Linked, Symlinked)
        ),
        ?assertMatch({error, _}, shikisha_flow_git:names(bin(Repo), Base, ~"nope"))
    after
        rm(Repo)
    end.
