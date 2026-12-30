-module(shikisha_sandbox_tests).

-include_lib("eunit/include/eunit.hrl").

spec() ->
    #{
        home => "/home/u",
        cwd => "/home/u/ai/r-flow-1",
        git =>
            {worktree, "/home/u/ai/r-flow-1/.git", "/home/u/ai/r/.git/worktrees/r-flow-1",
                "/home/u/ai/r/.git"},
        links => [{"/bin", "usr/bin"}, {"/lib64", none}],
        env => [{"HOME", "/home/u"}, {"PATH", "/usr/bin"}],
        loaded => [".pi", ".envrc"],
        guarded => ["/home/u/.cache/shikisha", "/home/u/.pi", "/run/user/1000"]
    }.

%% The box is an allow list: no root, `/mnt`, `/run`, `/var` or home beyond
%% what is named; no network or other shared namespace; no environment of
%% the daemon's but what is named.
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
    ?assert(pair(["--chdir", "/home/u/ai/r-flow-1"], Args)),
    Clear = index(["--clearenv"], Args),
    ?assert(Clear > 0),
    ?assert(index(["--setenv", "PATH", "/usr/bin"], Args) > Clear),
    ?assertEqual(2, length([set || "--setenv" <- Args])).

%% A worktree writes its directory, its own git directory, the objects and
%% the refs of flows. The rest of the repository and the files that say
%% where the git directories are stay read only, mounted after.
written_test() ->
    Args = shikisha_sandbox:args(spec()),
    Common = "/home/u/ai/r/.git",
    Own = Common ++ "/worktrees/r-flow-1",
    Tree = "/home/u/ai/r-flow-1",
    ?assert(pair(["--bind-try", Tree, Tree], Args)),
    ?assertNot(pair(["--bind-try", Common, Common], Args)),
    Read = index(["--ro-bind-try", Common, Common], Args),
    ?assert(Read > index(["--bind-try", Tree, Tree], Args)),
    [
        ?assert(index(["--bind-try", Path, Path], Args) > Read)
     || Path <- [
            Common ++ "/objects",
            Common ++ "/refs/heads/flow",
            Common ++ "/logs/refs/heads/flow",
            Own
        ]
    ],
    [
        ?assert(index(["--ro-bind", Path, Path], Args) > index(["--bind-try", Own, Own], Args))
     || Path <- [Own ++ "/gitdir", Own ++ "/commondir", Own ++ "/config.worktree"]
    ],
    ?assert(index(["--ro-bind", Tree ++ "/.git"], Args) > index(["--bind-try", Tree], Args)),
    %% Only the files that load by themselves and were there are mounted,
    %% and never with `-try`: a link planted later is never followed.
    [
        ?assert(index(["--ro-bind", Tree ++ "/" ++ Name], Args) > index(["--bind-try", Tree], Args))
     || Name <- [".pi", ".envrc"]
    ],
    [
        ?assertNot(lists:member(Tree ++ "/" ++ Name, Args))
     || Name <- [".claude", "mise.toml", ".mcp.json"]
    ],
    ?assertNot(pair(["--ro-bind-try", Tree], Args)),
    ?assert(index(["--bind-try", Tree], Args) > index(["--tmpfs", "/home/u"], Args)).

%% A checkout's `.git` is read only whole.
checkout_test() ->
    Args = shikisha_sandbox:args((spec())#{cwd := "/home/u/r", git := {checkout, "/home/u/r/.git"}}),
    ?assert(
        index(["--ro-bind", "/home/u/r/.git"], Args) > index(["--bind-try", "/home/u/r"], Args)
    ),
    ?assertNot(pair(["--bind-try", "/home/u/r/.git"], Args)).

%% A box never writes `/`, home or above it, or a toolchain it reads.
safe_test() ->
    ?assertEqual(ok, shikisha_sandbox:safe(spec())),
    [
        ?assertEqual({error, unsafe}, shikisha_sandbox:safe((spec())#{cwd := Cwd}))
     || Cwd <- [
            "/",
            "/home",
            "/home/u",
            "/home/u/.local",
            "/home/u/.local/bin/x",
            "/home/u/.cache",
            "/home/u/.cache/shikisha/x",
            "/home/u/.pi",
            "/run/user",
            "/run/user/1000/x"
        ]
    ],
    [
        ?assertEqual({error, unsafe}, shikisha_sandbox:safe((spec())#{git := Git}))
     || Git <- [
            {worktree, "/x/.git", "/home", "/a/.git"},
            {worktree, "/x/.git", "/home/u", "/home/u/.git"},
            {worktree, "/x/.git", "/a/.git/worktrees/b", "/home/u/.local/bin/.git"}
        ]
    ].

real_test() ->
    Dir = tmp(),
    try
        ok = filelib:ensure_path(Dir ++ "/a/b"),
        ok = file:make_symlink("a/b", Dir ++ "/rel"),
        ok = file:make_symlink(Dir ++ "/a", Dir ++ "/abs"),
        ok = file:make_symlink("loop", Dir ++ "/loop"),
        ?assertEqual({ok, Dir ++ "/a/b"}, shikisha_sandbox:real(Dir ++ "/rel")),
        ?assertEqual({ok, Dir ++ "/a/b"}, shikisha_sandbox:real(Dir ++ "/abs/b")),
        ?assertEqual({ok, Dir ++ "/a"}, shikisha_sandbox:real(Dir ++ "/rel/..")),
        ?assertEqual({ok, Dir ++ "/a/b"}, shikisha_sandbox:real(Dir ++ "/./a//b/")),
        ?assertEqual({ok, "/"}, shikisha_sandbox:real("/..")),
        ?assertEqual(error, shikisha_sandbox:real(Dir ++ "/missing")),
        ?assertEqual(error, shikisha_sandbox:real(Dir ++ "/loop")),
        ?assertEqual(error, shikisha_sandbox:real("relative"))
    after
        file:del_dir_r(Dir)
    end.

git_test() ->
    Dir = tmp(),
    try
        Repo = Dir ++ "/r",
        Tree = Dir ++ "/r-flow-1",
        Own = Repo ++ "/.git/worktrees/r-flow-1",
        ok = filelib:ensure_path(Own),
        ok = filelib:ensure_path(Tree),
        ok = file:write_file(Own ++ "/commondir", ~"../..\n"),
        ok = file:write_file(Own ++ "/gitdir", [Tree, "/.git\n"]),
        ok = file:write_file(Tree ++ "/.git", ["gitdir: ", Own, "\n"]),
        Worktree = {worktree, Tree ++ "/.git", Own, Repo ++ "/.git"},
        ?assertEqual(Worktree, shikisha_sandbox:git(Tree)),
        ?assertEqual({checkout, Repo ++ "/.git"}, shikisha_sandbox:git(Repo)),
        ?assertEqual(none, shikisha_sandbox:git(Dir)),
        %% The own directory does not point back at this worktree.
        ok = file:write_file(Own ++ "/gitdir", [Dir, "/other/.git\n"]),
        ?assertEqual(none, shikisha_sandbox:git(Tree)),
        ok = file:write_file(Own ++ "/gitdir", [Tree, "/.git\n"]),
        %% The repository is not a `.git` directory the own one is under.
        ok = file:write_file(Own ++ "/commondir", [Dir, "\n"]),
        ?assertEqual(none, shikisha_sandbox:git(Tree)),
        ok = file:write_file(Own ++ "/commondir", ~"../..\n"),
        %% The `.git` file names another place.
        ok = file:write_file(Tree ++ "/.git", ["gitdir: ", Dir, "\n"]),
        ?assertEqual(none, shikisha_sandbox:git(Tree)),
        ok = file:write_file(Tree ++ "/.git", ~"gitdir: relative/path\n"),
        ?assertEqual(none, shikisha_sandbox:git(Tree))
    after
        file:del_dir_r(Dir)
    end.

%% A file the box would mount from where it writes is refused when it is a
%% link, and only what is there is mounted.
mounted_test_() ->
    case os:find_executable("bwrap") of
        false -> [];
        _ -> {timeout, 30, fun mounted/0}
    end.

mounted() ->
    Dir = tmp(),
    try
        Repo = Dir ++ "/r",
        Tree = Dir ++ "/r-flow-1",
        Own = Repo ++ "/.git/worktrees/r-flow-1",
        ok = filelib:ensure_path(Own),
        ok = filelib:ensure_path(Tree ++ "/.pi"),
        ok = file:write_file(Own ++ "/commondir", ~"../..\n"),
        ok = file:write_file(Own ++ "/gitdir", [Tree, "/.git\n"]),
        ok = file:write_file(Tree ++ "/.git", ["gitdir: ", Own, "\n"]),
        ok = file:write_file(Own ++ "/config.worktree", <<>>),
        Spec = (spec())#{cwd := Tree, git := shikisha_sandbox:git(Tree), guarded := []},
        ?assertMatch({worktree, _, _, _}, maps:get(git, Spec)),
        Allowed = boxed(Tree),
        ?assertMatch(#{command := _}, Allowed),
        #{command := Command} = Allowed,
        ?assert(pair(["--ro-bind", Tree ++ "/.pi", Tree ++ "/.pi"], Command)),
        ?assertNot(lists:member(Tree ++ "/.claude", Command)),
        ok = file:make_symlink("../..", Tree ++ "/.claude"),
        ?assertEqual(none, boxed(Tree)),
        ok = file:delete(Tree ++ "/.claude"),
        ok = file:delete(Own ++ "/config.worktree"),
        ok = file:make_symlink("/etc/hostname", Own ++ "/config.worktree"),
        ?assertEqual(none, boxed(Tree)),
        ok = file:delete(Own ++ "/config.worktree"),
        ?assertMatch(#{command := _}, boxed(Tree)),
        %% Another repository under the directory.
        ok = filelib:ensure_path(Tree ++ "/sub/.git"),
        ?assertEqual(none, boxed(Tree)),
        ok = file:del_dir_r(Tree ++ "/sub"),
        ok = filelib:ensure_path(Tree ++ "/_build/default/lib/dep/.git"),
        ?assertMatch(#{command := _}, boxed(Tree)),
        %% Not the top of a repository.
        ?assertEqual(none, boxed(Tree ++ "/.pi"))
    after
        application:unset_env(shikisha, sandbox),
        file:del_dir_r(Dir)
    end.

boxed(Dir) ->
    application:set_env(shikisha, sandbox, #{agents => [pi], allow => [~"bash"]}),
    shikisha_sandbox:box(pi, list_to_binary(Dir), none).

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
            git => none,
            links => [{Path, target(Path)} || Path <- ["/bin", "/sbin", "/lib", "/lib64"]],
            env => [{"PATH", "/usr/bin:/bin"}, {"HOME", Home}],
            loaded => [],
            guarded => []
        },
        Args = shikisha_sandbox:args(Spec),
        true = os:putenv("SHIKISHA_LEAK", "leaked"),
        case shikisha_sandbox:check([Bwrap | Args]) of
            {error, no_box} ->
                ok;
            Checked ->
                ?assertEqual(ok, Checked),
                Out = shikisha_admission:output(
                    Bwrap,
                    Args ++
                        [
                            "--",
                            "/bin/sh",
                            "-c",
                            "touch inside " ++ Outside ++ "; ls; echo ${SHIKISHA_LEAK:-clear}"
                        ]
                ),
                ?assertEqual(~"inside\nclear\n", Out),
                ?assertEqual({ok, ["inside"]}, file:list_dir(Dir)),
                ?assertNot(filelib:is_file(Outside))
        end
    after
        os:unsetenv("SHIKISHA_LEAK"),
        file:del_dir_r(Dir),
        file:delete(Outside)
    end.

%% In a worktree a commit lands on the flow's branch, and nothing moves
%% another branch, the repository's settings or where the git directories
%% are.
worktree_test_() ->
    case {os:find_executable("bwrap"), os:find_executable("git")} of
        {[_ | _] = Bwrap, [_ | _] = Git} ->
            {timeout, 30, fun() -> worktree(Bwrap, Git) end};
        _ ->
            []
    end.

worktree(Bwrap, Git) ->
    Dir = tmp(),
    Repo = Dir ++ "/r",
    Tree = Dir ++ "/r-flow-1",
    try
        ok = filelib:ensure_path(Repo),
        Id = ["-c", "user.name=t", "-c", "user.email=t@example.com"],
        Run = fun(Args) -> {ok, 0, _} = shikisha_admission:exited(Git, Args, 65536, 10000) end,
        Run(["-C", Repo, "init", "--quiet", "-b", "main"]),
        Run(["-C", Repo | Id] ++ ["commit", "--quiet", "--allow-empty", "-m", "base"]),
        Run(["-C", Repo, "worktree", "add", "--quiet", "-b", "flow/1", Tree]),
        application:set_env(shikisha, sandbox, #{agents => [pi], allow => [~"bash"]}),
        case shikisha_sandbox:box(pi, list_to_binary(Tree), none) of
            none ->
                %% Only where bwrap cannot make a box at all.
                ?assertEqual(
                    undefined, shikisha_admission:output(Bwrap, ["--unshare-all", "true"])
                );
            #{command := [_ | Args], cwd := Cwd} ->
                ?assertEqual(Tree, Cwd),
                Boxed = fun(Script) ->
                    shikisha_admission:output(Bwrap, Args ++ ["--", "/bin/sh", "-c", Script])
                end,
                Commit =
                    "git -c user.name=t -c user.email=t@example.com commit --quiet "
                    "--allow-empty -m work && echo committed",
                ?assertEqual(~"committed\n", Boxed(Commit)),
                [
                    ?assertEqual(
                        ~"refused\n", Boxed("{ " ++ Script ++ "; } 2>/dev/null || echo refused")
                    )
                 || Script <- [
                        "git update-ref refs/heads/main HEAD",
                        "git update-ref refs/replace/x HEAD",
                        "echo x >> ../r/.git/config",
                        "echo x > ../r/.git/hooks/post-checkout",
                        "echo 'gitdir: /' > .git",
                        "echo / > ../r/.git/worktrees/r-flow-1/commondir",
                        "echo x > ../r/.git/worktrees/r-flow-1/config.worktree"
                    ]
                ],
                %% A link planted where a mounted file could have been is
                %% never followed by the next command.
                ?assertEqual(
                    ~"closed\n",
                    Boxed(
                        "ln -s ../../../../../../.. .claude; ln -s / .envrc; "
                        "test ! -e /mnt && test ! -e .claude/mnt && echo closed"
                    )
                ),
                ?assertEqual(
                    ~"closed\n", Boxed("test ! -e /mnt && test ! -e /run/user && echo closed")
                ),
                {ok, Main} = file:read_file(Repo ++ "/.git/refs/heads/main"),
                {ok, Flow} = file:read_file(Repo ++ "/.git/refs/heads/flow/1"),
                ?assertNotEqual(Main, Flow)
        end
    after
        application:unset_env(shikisha, sandbox),
        file:del_dir_r(Dir)
    end.

target(Path) ->
    case file:read_link(Path) of
        {ok, Target} -> Target;
        _ -> none
    end.

%% A new directory under `/tmp`, by its real path: on macOS `/tmp` is a link.
tmp() ->
    Made = "/tmp/" ++ name(),
    ok = file:make_dir(Made),
    {ok, Dir} = shikisha_sandbox:real(Made),
    Dir.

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
