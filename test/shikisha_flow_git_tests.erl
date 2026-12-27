-module(shikisha_flow_git_tests).

-include_lib("eunit/include/eunit.hrl").

name_test() ->
    {Path, Branch} = shikisha_flow_git:name(~"/w/app", 7),
    ?assertMatch(<<"/w/app-flow-", _:8/binary, "-", _:6/binary, "-7">>, Path),
    <<"/w/app-flow-", Stamp/binary>> = Path,
    ?assertEqual(<<"flow/", Stamp/binary>>, Branch).

%% Without a remote the worktree starts from `main`, never from the branch
%% the checkout is on, and the diff covers what is committed and what is
%% not.
worktree_test_() ->
    {setup, fun repo/0, fun rm/1, fun(Repo) ->
        Main = git(Repo, "rev-parse main"),
        _ = commit(Repo, "feature", ~"f\n"),
        {ok, #{root := Root, path := Path, branch := Branch, base := Base}} =
            shikisha_flow_git:worktree(Repo, 3),
        ok = file:write_file(filename:join(Path, "README"), ~"y\n"),
        {ok, Diff} = shikisha_flow_git:diff(Path, Base),
        None = bin(filename:join(filename:dirname(Repo), "none")),
        ok = file:make_dir(None),
        [
            ?_assertEqual(Repo, Root),
            ?_assertEqual(Main, Base),
            ?_assertNotEqual(Main, git(Repo, "rev-parse HEAD")),
            ?_assertEqual(Branch, git(Path, "rev-parse --abbrev-ref HEAD")),
            ?_assertMatch({_, _}, binary:match(Diff, ~"+y")),
            ?_assertEqual(
                {error, git_failed}, shikisha_flow_git:worktree(None, 4)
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
    _ = sh(["git -C ", Repo, " add README"]),
    _ = sh(["git -C ", Repo, " -c user.name=t -c user.email=t@example.invalid commit -q -m i"]),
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
