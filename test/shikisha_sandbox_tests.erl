-module(shikisha_sandbox_tests).

-include_lib("eunit/include/eunit.hrl").

spec() ->
    #{
        home => "/home/u",
        cwd => "/home/u/ai/r-flow-1",
        git => ["/home/u/ai/r/.git/worktrees/r-flow-1", "/home/u/ai/r/.git"],
        links => [{"/bin", "usr/bin"}, {"/lib64", none}]
    }.

%% The box is an allow list: no root, `/mnt`, `/run`, `/var` or home beyond
%% what is named; no network or other shared namespace.
allow_list_test() ->
    Args = shikisha_sandbox:args(spec()),
    ?assertNot(lists:member("/mnt", Args)),
    ?assertNot(lists:member("/run", Args)),
    ?assertNot(lists:member("/var", Args)),
    ?assertNot(lists:member("/home/u/.ssh", Args)),
    ?assertNot(lists:member("/home/u/.config/gh", Args)),
    ?assertNot(lists:member("/home/u/.cache/shikisha", Args)),
    ?assertNot(pair(["--ro-bind", "/", "/"], Args)),
    ?assert(pair(["--tmpfs", "/home/u"], Args)),
    ?assert(pair(["--symlink", "usr/bin", "/bin"], Args)),
    ?assert(pair(["--ro-bind-try", "/lib64", "/lib64"], Args)),
    ?assert(pair(["--ro-bind-try", "/home/u/.cache/rebar3", "/home/u/.cache/rebar3"], Args)),
    ?assert(lists:member("--unshare-all", Args)),
    ?assert(lists:member("--new-session", Args)),
    ?assert(lists:member("--die-with-parent", Args)),
    ?assert(pair(["--unsetenv", "WSL_INTEROP"], Args)),
    ?assert(pair(["--chdir", "/home/u/ai/r-flow-1"], Args)).

%% The session's directory and git directories are written, but what runs
%% when the operator uses git outside is read only, mounted after.
written_test() ->
    Args = shikisha_sandbox:args(spec()),
    Rw = index(["--bind-try", "/home/u/ai/r/.git", "/home/u/ai/r/.git"], Args),
    ?assert(pair(["--bind-try", "/home/u/ai/r-flow-1", "/home/u/ai/r-flow-1"], Args)),
    [
        ?assert(
            index(
                ["--ro-bind-try", "/home/u/ai/r/.git/" ++ Name, "/home/u/ai/r/.git/" ++ Name], Args
            ) > Rw
        )
     || Name <- ["config", "config.worktree", "hooks"]
    ],
    ?assert(
        index(["--bind-try", "/home/u/ai/r-flow-1"], Args) > index(["--tmpfs", "/home/u"], Args)
    ).

git_test() ->
    Dir = tmp(),
    try
        Repo = Dir ++ "/r",
        Tree = Dir ++ "/r-flow-1",
        Own = Repo ++ "/.git/worktrees/r-flow-1",
        ok = filelib:ensure_path(Own),
        ok = filelib:ensure_path(Tree),
        ok = file:write_file(Own ++ "/commondir", ~"../..\n"),
        ok = file:write_file(Tree ++ "/.git", ["gitdir: ", Own, "\n"]),
        ?assertEqual([Own, Repo ++ "/.git"], shikisha_sandbox:git(Tree)),
        ?assertEqual([Repo ++ "/.git"], shikisha_sandbox:git(Repo)),
        ?assertEqual([], shikisha_sandbox:git(Dir)),
        ok = file:write_file(Tree ++ "/.git", ~"gitdir: relative/path\n"),
        ?assertEqual([], shikisha_sandbox:git(Tree))
    after
        file:del_dir_r(Dir)
    end.

%% Only pi gets a box, never a conductor, and only when the config names it.
box_test() ->
    application:set_env(shikisha, sandbox, #{agents => [pi], allow => [~"bash"]}),
    try
        ?assertEqual(none, shikisha_sandbox:box(opencode, ~"/tmp", none)),
        ?assertEqual(none, shikisha_sandbox:box(pi, ~"/tmp", 7)),
        application:set_env(shikisha, sandbox, #{agents => [], allow => [~"bash"]}),
        ?assertEqual(none, shikisha_sandbox:box(pi, ~"/tmp", none))
    after
        application:unset_env(shikisha, sandbox)
    end.

allowed_test() ->
    ?assertEqual([~"bash", ~"edit"], shikisha_sandbox:allowed([~"edit", ~"x", ~"bash"])),
    ?assertEqual([], shikisha_sandbox:allowed(~"bash")).

%% Where `bwrap` runs, a box built here keeps the network, `/mnt` and the
%% host's sockets out, and a command in it writes only its directory.
live_test_() ->
    case os:find_executable("bwrap") of
        false ->
            [];
        Bwrap ->
            {timeout, 30, fun() -> live(Bwrap) end}
    end.

live(Bwrap) ->
    Name = name(),
    Dir = "/tmp/" ++ Name,
    ok = file:make_dir(Dir),
    [$/ | _] = Home = os:getenv("HOME"),
    Outside = Home ++ "/" ++ Name,
    try
        Spec = #{
            home => Home,
            cwd => Dir,
            git => [],
            links => [{Path, target(Path)} || Path <- ["/bin", "/sbin", "/lib", "/lib64"]]
        },
        Args = shikisha_sandbox:args(Spec),
        case shikisha_sandbox:check([Bwrap | Args]) of
            {error, no_box} ->
                ok;
            Checked ->
                ?assertEqual(ok, Checked),
                Out = shikisha_admission:output(
                    Bwrap,
                    Args ++
                        ["--", "/bin/sh", "-c", "touch inside " ++ Outside ++ "; ls"]
                ),
                ?assertEqual(~"inside\n", Out),
                ?assertEqual({ok, ["inside"]}, file:list_dir(Dir)),
                ?assertNot(filelib:is_file(Outside))
        end
    after
        file:del_dir_r(Dir),
        file:delete(Outside)
    end.

target(Path) ->
    case file:read_link(Path) of
        {ok, Target} -> Target;
        _ -> none
    end.

tmp() ->
    "/tmp/" ++ name().

name() ->
    "shikisha-box-" ++ integer_to_list(erlang:unique_integer([positive])).

pair(Part, List) ->
    index(Part, List) > 0.

index(Part, List) ->
    index(Part, List, 1).

index(_Part, [], _N) ->
    0;
index(Part, [_ | Rest] = List, N) ->
    case lists:prefix(Part, List) of
        true -> N;
        false -> index(Part, Rest, N + 1)
    end.
