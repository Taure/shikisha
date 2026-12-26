-module(shikisha_flow_git_tests).

-include_lib("eunit/include/eunit.hrl").

name_test() ->
    {Path, Branch} = shikisha_flow_git:name(~"/w/app", 7),
    ?assertMatch(<<"/w/app-flow-", _:8/binary, "-", _:6/binary, "-7">>, Path),
    <<"/w/app-flow-", Stamp/binary>> = Path,
    ?assertEqual(<<"flow/", Stamp/binary>>, Branch).

%% Without a remote the worktree starts from HEAD, and the diff covers what
%% is committed and what is not.
worktree_test_() ->
    {setup, fun repo/0, fun rm/1, fun(Repo) ->
        {ok, #{root := Root, path := Path, branch := Branch, base := Base}} =
            shikisha_flow_git:worktree(Repo, 3),
        ok = file:write_file(filename:join(Path, "README"), ~"y\n"),
        {ok, Diff} = shikisha_flow_git:diff(Path, Base),
        None = bin(filename:join(filename:dirname(Repo), "none")),
        ok = file:make_dir(None),
        [
            ?_assertEqual(Repo, Root),
            ?_assertEqual(git(Repo, "rev-parse HEAD"), Base),
            ?_assertEqual(Branch, git(Path, "rev-parse --abbrev-ref HEAD")),
            ?_assertMatch({_, _}, binary:match(Diff, ~"+y")),
            ?_assertEqual(
                {error, git_failed}, shikisha_flow_git:worktree(None, 4)
            )
        ]
    end}.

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
