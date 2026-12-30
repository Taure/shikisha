-module(shikisha_flow_git).

-export([worktree/2, snapshot/2, moved/3, standing/1, repository/2, place/2, diff/3, name/2]).
-export([push/3, subject/1, deps/1, commit/2, head/1, origin/1, names/3, main/1]).

-define(GIT, ["/usr/bin/git", "/usr/local/bin/git", "/opt/homebrew/bin/git"]).
-define(OUT_MAX, 65536).
-define(FETCH_MS, 30000).
-define(GIT_MS, 10000).
-define(PUSH_MS, 60000).
-define(PUSH_MAX, 16384).
-define(DIFF_MAX, 4194304).
-define(DEPS_MS, 300000).
-define(ADD_MS, 120000).
-define(DEPS_MAX, 65536).
-define(HARDENED, [
    "--no-replace-objects",
    "-c",
    "core.hooksPath=/dev/null",
    "-c",
    "core.fsmonitor=false",
    "-c",
    "diff.ignoreSubmodules=all"
]).
-define(SYMREF, ~B"^ref: refs/heads/([A-Za-z0-9][A-Za-z0-9._/-]{0,200})\tHEAD$").

-type tree() :: #{root := binary(), path := binary(), branch := binary() | none, base := binary()}.

-export_type([tree/0]).

%% What the commit `Head` changed since `Base`, as text whatever a
%% `.gitattributes` says. Only commits are read, never the worktree.
-spec diff(binary(), binary(), binary()) -> {ok, binary()} | {error, term()}.
diff(Cwd, Base, Head) ->
    maybe
        {ok, Git} ?= git(),
        ran(
            shikisha_admission:output(
                Git,
                ?HARDENED ++
                    [
                        "-C",
                        chars(Cwd),
                        "diff",
                        "--no-color",
                        "--no-ext-diff",
                        "--text",
                        "--no-textconv",
                        "--ignore-submodules=all",
                        chars(Base),
                        chars(Head)
                    ],
                ?DIFF_MAX,
                ?GIT_MS
            )
        )
    end.

%% The paths the commit `Head` changed since `Base`, renames as both their
%% old and new path, so that a standing order sees every path a change
%% touches. `diff-tree` is plumbing: no setting hides a submodule from it,
%% and only its stdout is read. A change that makes or touches a gitlink or
%% a link is refused: an order acts on files only.
-spec names(binary(), binary(), binary()) -> {ok, [binary()]} | {error, term()}.
names(Cwd, Base, Head) ->
    maybe
        {ok, Git} ?= git(),
        {ok, Out} ?=
            ran(
                shikisha_admission:output(
                    Git,
                    ?HARDENED ++
                        [
                            "-C",
                            chars(Cwd),
                            "diff-tree",
                            "-r",
                            "-z",
                            "--no-renames",
                            "--no-commit-id",
                            chars(Base),
                            chars(Head)
                        ],
                    ?DIFF_MAX
                )
            ),
        changes(binary:split(Out, <<0>>, [global]), [])
    end.

changes([<<$:, Modes/binary>>, Path | Rest], Paths) when Path =/= <<>> ->
    case binary:split(Modes, ~" ", [global]) of
        [Old, New | _] when Old =:= ~"160000"; New =:= ~"160000" -> {error, {gitlink, Path}};
        [Old, New | _] when Old =:= ~"120000"; New =:= ~"120000" -> {error, {link, Path}};
        [_, _ | _] -> changes(Rest, [Path | Paths]);
        _ -> {error, unreadable}
    end;
changes([<<>>], Paths) ->
    {ok, lists:reverse(Paths)};
changes([], Paths) ->
    {ok, lists:reverse(Paths)};
changes(_, _Paths) ->
    {error, unreadable}.

%% The main checkout of the repository `Cwd` is in, also from a worktree.
-spec main(binary()) -> {ok, binary()} | {error, term()}.
main(Cwd) ->
    maybe
        {ok, Git} ?= git(),
        root(Git, Cwd)
    end.

%% Pushes a flow's own branch to origin, never with force: the only push a
%% flow makes, on the operator's approval. What git said comes back when it
%% fails. The branch is pushed only as the gate's diff showed it: at the
%% commit `Shown` the diff was made of, checked out, with nothing tracked
%% left uncommitted and no gitlink staged.
-spec push(binary(), binary(), binary()) -> ok | {error, binary()}.
push(Cwd, <<"flow/", _/binary>> = Branch, Shown) ->
    case git() of
        {ok, Git} ->
            case shown(Git, Cwd, Branch, Shown) of
                ok ->
                    Args = ["-C", Cwd, "push", "--quiet", "--set-upstream", "origin", Branch],
                    Hardened = ?HARDENED ++ [chars(Arg) || Arg <- Args],
                    case shikisha_admission:exited(Git, Hardened, ?PUSH_MAX, ?PUSH_MS) of
                        {ok, 0, _Out} -> ok;
                        {ok, _Status, Out} -> {error, Out};
                        undefined -> {error, ~"git push did not finish"}
                    end;
                {error, Reason} ->
                    {error, Reason}
            end;
        {error, _} ->
            {error, ~"git was not found"}
    end;
push(_Cwd, _Branch, _Shown) ->
    {error, ~"not a branch of a flow"}.

%% The commit `HEAD` is in `Cwd`.
-spec head(binary()) -> {ok, binary()} | {error, term()}.
head(Cwd) ->
    maybe
        {ok, Git} ?= git(),
        line(run(Git, ["-C", Cwd, "rev-parse", "--verify", "--quiet", ~"HEAD"], ?GIT_MS))
    end.

%% The URL of `origin` as configured, before any `insteadOf` rewrites it.
-spec origin(binary()) -> {ok, binary()} | {error, term()}.
origin(Cwd) ->
    maybe
        {ok, Git} ?= git(),
        line(run(Git, ["-C", Cwd, "config", "--get", "remote.origin.url"], ?GIT_MS))
    end.

%% Whether what was shown is what the branch holds: `HEAD` is the branch at
%% `Shown`, no tracked file differs from it, and the index holds nothing
%% else, a gitlink included. Comparing the index to `HEAD` runs nothing in
%% a nested repository.
shown(Git, Cwd, Branch, Shown) ->
    Head = line(run(Git, ["-C", Cwd, "rev-parse", "--verify", "--quiet", ~"HEAD"], ?GIT_MS)),
    Tip = line(
        run(
            Git,
            ["-C", Cwd, "rev-parse", "--verify", "--quiet", <<"refs/heads/", Branch/binary>>],
            ?GIT_MS
        )
    ),
    Status = run(
        Git,
        ["-C", Cwd, "status", "--porcelain", "--untracked-files=no", "--ignore-submodules=all"],
        ?GIT_MS
    ),
    case {Head, Tip, Status} of
        {{ok, Shown}, {ok, Shown}, <<>>} ->
            staged(Git, Cwd);
        {{ok, Commit}, {ok, Commit}, <<>>} ->
            {error, ~"the branch moved after its diff was shown"};
        {{ok, _}, {ok, _}, <<>>} ->
            {error, ~"HEAD is not the flow's branch"};
        {_, _, Out} when is_binary(Out), Out =/= <<>> -> {error, ~"changes are not committed"};
        _ ->
            {error, ~"the flow's branch was not found"}
    end.

staged(Git, Cwd) ->
    Cached = ["-C", Cwd, "diff", "--cached", "--quiet", "--ignore-submodules=none", "HEAD"],
    case exited(Git, Cached, ?GIT_MS) of
        {ok, 0, _} -> ok;
        _ -> {error, ~"the index differs from the commit shown"}
    end.

%% Commits what an author left in `Cwd`, everything git does not ignore,
%% with `Message`: authors whose commands run in a box cannot write the
%% repository (`docs/adr/0001-sandbox.md`). Hooks do not run. A worktree
%% that holds another repository is not committed: to see whether a
%% gitlink is dirty, git runs in it with that repository's own settings.
-spec commit(binary(), binary()) -> committed | unchanged | {error, binary()}.
commit(Cwd, Message) ->
    case git() of
        {ok, Git} -> committed(Git, Cwd, Message);
        {error, _} -> {error, ~"git was not found"}
    end.

%% Whatever fails after `add` takes the index back to `HEAD`, so that no
%% gitlink it staged is left there.
committed(Git, Cwd, Message) ->
    case unlinked(Git, Cwd) of
        ok -> undone(Git, Cwd, staged(Git, Cwd, Message));
        {error, _} = Failed -> undone(Git, Cwd, Failed)
    end.

staged(Git, Cwd, Message) ->
    maybe
        ok ?= added(Git, Cwd),
        ok ?= unlinked(Git, Cwd),
        Cached = ["-C", Cwd, "diff", "--cached", "--quiet", "--ignore-submodules=all"],
        {ok, 1, _} ?= exited(Git, Cached, ?GIT_MS),
        Commit = ["-C", Cwd, "commit", "--quiet", "--no-verify", "-m", Message],
        {ok, 0, _} ?= exited(Git, Commit, ?GIT_MS),
        committed
    else
        {ok, 0, _} -> unchanged;
        {ok, _, Out} -> {error, Out};
        {error, Reason} -> {error, Reason};
        undefined -> {error, ~"git did not finish"}
    end.

%% `git add` is given time for a large tree. One that is stopped leaves its
%% lock, which only the daemon can have taken and the box cannot remove.
added(Git, Cwd) ->
    case exited(Git, ["-C", Cwd, "add", "--all"], ?ADD_MS) of
        {ok, 0, _} ->
            ok;
        {ok, _, Out} ->
            {error, Out};
        undefined ->
            {error, ~"git add did not finish"}
    end.

undone(Git, Cwd, {error, _} = Failed) ->
    unlock(Git, Cwd),
    _ = run(Git, ["-C", Cwd, "read-tree", "HEAD"], ?GIT_MS),
    unlock(Git, Cwd),
    Failed;
undone(_Git, _Cwd, Done) ->
    Done.

unlock(Git, Cwd) ->
    case line(run(Git, ["-C", Cwd, "rev-parse", "--absolute-git-dir"], ?GIT_MS)) of
        {ok, Dir} ->
            _ = file:delete(filename:join(Dir, ~"index.lock")),
            ok;
        {error, _} ->
            ok
    end.

%% No gitlink in the index.
unlinked(Git, Cwd) ->
    case run(Git, ["-C", Cwd, "ls-files", "--stage", "-z"], ?GIT_MS, ?DIFF_MAX) of
        Out when is_binary(Out) ->
            case [Entry || <<"160000 ", _/binary>> = Entry <- binary:split(Out, <<0>>, [global])] of
                [] ->
                    ok;
                [_ | _] ->
                    {error, ~"the worktree holds another git repository"}
            end;
        undefined ->
            {error, ~"git ls-files did not finish"}
    end.

exited(Git, Args, Ms) ->
    shikisha_admission:exited(Git, ?HARDENED ++ [chars(Arg) || Arg <- Args], ?PUSH_MAX, Ms).

%% The subject of the newest commit in `Cwd`.
-spec subject(binary()) -> {ok, binary()} | {error, term()}.
subject(Cwd) ->
    maybe
        {ok, Git} ?= git(),
        line(run(Git, ["-C", Cwd, "log", "-1", "--format=%s"], ?GIT_MS))
    end.

%% A new worktree beside the repository `Cwd` is in, on a branch of its own
%% made from the latest default branch (`latest/2`), never from the branch
%% the checkout is on. The base is kept as the commit it was then. `git` is
%% run by its full path and without a shell.
-spec worktree(binary(), pos_integer()) -> {ok, tree()} | {error, term()}.
worktree(Cwd, Id) ->
    maybe
        {ok, Git} ?= git(),
        {ok, Root} ?= root(Git, Cwd),
        {ok, Base} ?= latest(Git, Root),
        {Path, Branch} = name(Root, Id),
        Add = ["-C", Root, "worktree", "add", "--quiet", "-b", Branch, Path, Base],
        {ok, _} ?= ran(run(Git, Add, ?GIT_MS)),
        _ = deps(Path),
        {ok, #{root => Root, path => Path, branch => Branch, base => Base}}
    else
        {error, Reason} -> {error, Reason}
    end.

%% A build's dependencies, fetched before its author starts, where commands
%% run in a box without the network (`docs/adr/0001-sandbox.md`): for a
%% rebar3 project, `get-deps` for the default and the test profile, run in
%% the new worktree, which holds the repository as it came from the remote.
%% A failure is left for the author to see.
-spec deps(binary()) -> fetched | skipped | failed.
deps(Path) ->
    Boxed =
        case application:get_env(shikisha, sandbox) of
            {ok, #{agents := [_ | _]}} -> true;
            _ -> false
        end,
    Config = filename:join(Path, ~"rebar.config"),
    case {Boxed andalso filelib:is_regular(Config), os:find_executable("rebar3")} of
        {true, [$/ | _] = Rebar} ->
            Dir = chars(Path),
            Runs = [
                shikisha_admission:exited(Rebar, Args, ?DEPS_MAX, ?DEPS_MS, Dir)
             || Args <- [["get-deps"], ["as", "test", "get-deps"]]
            ],
            case [ok || {ok, 0, _} <- Runs] of
                [ok, ok] -> fetched;
                _ -> failed
            end;
        _ ->
            skipped
    end.

%% A worktree to read, for a plan: beside the repository, on no branch, at
%% the latest default branch, as a build starts from.
-spec snapshot(binary(), pos_integer()) -> {ok, tree()} | {error, term()}.
snapshot(Cwd, Id) ->
    maybe
        {ok, Git} ?= git(),
        {ok, Root} ?= root(Git, Cwd),
        {ok, Base} ?= latest(Git, Root),
        Path = <<Root/binary, "-plan-", (stamp(Id))/binary>>,
        Add = ["-C", Root, "worktree", "add", "--quiet", "--detach", Path, Base],
        {ok, _} ?= ran(run(Git, Add, ?GIT_MS)),
        {ok, #{root => Root, path => Path, branch => none, base => Base}}
    else
        {error, Reason} -> {error, Reason}
    end.

%% How many commits `To` has that `From` has not.
-spec moved(binary(), binary(), binary()) -> {ok, non_neg_integer()} | {error, term()}.
moved(Cwd, From, To) ->
    maybe
        {ok, Git} ?= git(),
        Range = <<From/binary, "..", To/binary>>,
        {ok, Count} ?= line(run(Git, ["-C", Cwd, "rev-list", "--count", Range], ?GIT_MS)),
        {Number, <<>>} ?= string:to_integer(Count),
        true ?= is_integer(Number) andalso Number >= 0,
        {ok, Number}
    else
        _ -> {error, git_failed}
    end.

%% The repository a conductor's proposal names: `Repo` read as a path
%% relative to the conductor's directory unless it is absolute, at or under
%% that directory once `.` and `..` are read, a directory, and in a git
%% repository. `none` names the conductor's own directory.
-spec repository(binary(), binary() | none) ->
    {ok, binary()} | {error, outside | not_a_directory | not_a_repo | no_git}.
repository(Cwd, none) ->
    repository(Cwd, ~".");
repository(Cwd, Repo) ->
    case place(Cwd, Repo) of
        {error, Reason} ->
            {error, Reason};
        {ok, Dir} ->
            case git() of
                {ok, Git} ->
                    case line(run(Git, ["-C", Dir, "rev-parse", "--show-toplevel"], ?GIT_MS)) of
                        {ok, _} -> {ok, Dir};
                        {error, _} -> {error, not_a_repo}
                    end;
                {error, no_git} ->
                    {error, no_git}
            end
    end.

joined(_Cwd, <<"/", _/binary>> = Repo) -> Repo;
joined(Cwd, Repo) -> <<Cwd/binary, "/", Repo/binary>>.

within(Dir, Dir) ->
    true;
within(Dir, ~"/") ->
    binary:first(Dir) =:= $/;
within(Dir, Base) ->
    Prefix = <<Base/binary, "/">>,
    binary:longest_common_prefix([Dir, Prefix]) =:= byte_size(Prefix).

%% The directory `Dir` names relative to `Cwd`, read lexically, where it is
%% `Cwd` or under it and is a directory.
-spec place(binary(), binary()) -> {ok, binary()} | {error, outside | not_a_directory}.
place(Cwd, Path) ->
    Dir = normal(joined(Cwd, Path)),
    case {within(Dir, normal(Cwd)), filelib:is_dir(Dir)} of
        {false, _} -> {error, outside};
        {true, false} -> {error, not_a_directory};
        {true, true} -> {ok, Dir}
    end.

%% An absolute path with `.` and `..` read, as the directories it names
%% and not through links. A `..` at the root stays at the root.
-spec normal(binary()) -> binary().
normal(Path) ->
    case filename:split(filename:absname(Path)) of
        [Root | Parts] when is_binary(Root) ->
            case unicode:characters_to_binary(filename:join([Root | walk(Parts, [])])) of
                Normal when is_binary(Normal) -> Normal
            end
    end.

walk([~"." | Rest], Seen) -> walk(Rest, Seen);
walk([~".." | Rest], [_ | Seen]) -> walk(Rest, Seen);
walk([~".." | Rest], []) -> walk(Rest, []);
walk([Part | Rest], Seen) -> walk(Rest, [Part | Seen]);
walk([], Seen) -> lists:reverse(Seen).

%% Where a checkout stands against its default branch as last fetched,
%% without fetching: its branch, how far behind and ahead, and whether it
%% has changes not committed. One line, or none outside a repository.
-spec standing(binary()) -> binary() | none.
standing(Cwd) ->
    maybe
        {ok, Git} ?= git(),
        {ok, Branch} ?= line(run(Git, ["-C", Cwd, "rev-parse", "--abbrev-ref", "HEAD"], ?GIT_MS)),
        Status = run(Git, ["-C", Cwd, "status", "--porcelain", "--ignore-submodules=all"], ?GIT_MS),
        true ?= is_binary(Status),
        Dirty =
            case string:trim(Status) of
                <<>> -> <<>>;
                _ -> ~", with changes that are not committed"
            end,
        iolist_to_binary([~"The checkout is on ", on(Branch), against(Git, Cwd), Dirty, ~"."])
    else
        _ -> none
    end.

on(~"HEAD") -> ~"no branch";
on(Branch) -> [~"branch ", Branch].

against(Git, Cwd) ->
    Refs = [~"origin/HEAD", ~"origin/main", ~"origin/master", ~"main", ~"master"],
    case [Ref || Ref <- Refs, ran(run(Git, verify(Cwd, Ref), ?GIT_MS)) =/= {error, git_failed}] of
        [Ref | _] ->
            Name =
                case line(run(Git, ["-C", Cwd, "rev-parse", "--abbrev-ref", Ref], ?GIT_MS)) of
                    {ok, Named} -> Named;
                    {error, _} -> Ref
                end,
            case {moved(Cwd, ~"HEAD", Ref), moved(Cwd, Ref, ~"HEAD")} of
                {{ok, Behind}, {ok, Ahead}} ->
                    [
                        ~", ",
                        integer_to_binary(Behind),
                        ~" commits behind and ",
                        integer_to_binary(Ahead),
                        ~" ahead of ",
                        Name,
                        ~" as last fetched"
                    ];
                _ ->
                    []
            end;
        [] ->
            []
    end.

verify(Cwd, Ref) ->
    ["-C", Cwd, "rev-parse", "--verify", "--quiet", <<Ref/binary, "^{commit}">>].

%% The main checkout of the repository `Cwd` is in, also from a worktree of
%% it, so that every worktree of a flow is made beside the repository.
root(Git, Cwd) ->
    maybe
        {ok, Top} ?=
            case line(run(Git, ["-C", Cwd, "rev-parse", "--show-toplevel"], ?GIT_MS)) of
                {ok, Found} -> {ok, Found};
                {error, _} -> {error, not_a_repo}
            end,
        Common = run(
            Git, ["-C", Cwd, "rev-parse", "--path-format=absolute", "--git-common-dir"], ?GIT_MS
        ),
        case line(Common) of
            {ok, Dir} ->
                case filename:basename(Dir) of
                    ~".git" -> {ok, filename:dirname(Dir)};
                    _ -> {ok, Top}
                end;
            {error, _} ->
                {ok, Top}
        end
    end.

%% With a remote `origin`: its default branch after a fetch that must
%% succeed, so that a build never starts from what an old fetch left. The
%% default branch is the one the remote names, else `origin/HEAD`,
%% `origin/main` or `origin/master`. Without one: `main`, else `master`.
latest(Git, Root) ->
    case run(Git, ["-C", Root, "remote"], ?GIT_MS) of
        undefined ->
            {error, git_failed};
        Remotes ->
            case lists:member(~"origin", binary:split(Remotes, ~"\n", [global])) of
                true -> fetched(Git, Root);
                false -> first(Git, Root, [~"main", ~"master"])
            end
    end.

fetched(Git, Root) ->
    case run(Git, ["-C", Root, "fetch", "--quiet", "origin"], ?FETCH_MS) of
        undefined ->
            {error, fetch_failed};
        _ ->
            Named = [<<"origin/", Branch/binary>> || Branch <- default(Git, Root)],
            first(Git, Root, Named ++ [~"origin/HEAD", ~"origin/main", ~"origin/master"])
    end.

%% The branch the remote says its HEAD is, as a name git would take.
default(Git, Root) ->
    Out = run(Git, ["-C", Root, "ls-remote", "--symref", "origin", "HEAD"], ?FETCH_MS),
    case
        is_binary(Out) andalso re:run(Out, ?SYMREF, [multiline, {capture, all_but_first, binary}])
    of
        {match, [Branch]} -> [Branch];
        _ -> []
    end.

first(Git, Root, [Ref | Refs]) ->
    case line(run(Git, verify(Root, Ref), ?GIT_MS)) of
        {ok, Commit} -> {ok, Commit};
        {error, _} -> first(Git, Root, Refs)
    end;
first(_Git, _Root, []) ->
    {error, no_default_branch}.

%% The directory and branch of flow `Id` of a repository at `Root`, named by
%% the time as well so that a later daemon's flow with the same id gets new
%% ones.
-spec name(binary(), pos_integer()) -> {binary(), binary()}.
name(Root, Id) ->
    Stamp = stamp(Id),
    Path = <<Root/binary, "-flow-", Stamp/binary>>,
    {Path, <<"flow/", Stamp/binary>>}.

stamp(Id) ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:universal_time(),
    iolist_to_binary(
        io_lib:format("~4..0B~2..0B~2..0B-~2..0B~2..0B~2..0B-~B", [Y, Mo, D, H, Mi, S, Id])
    ).

git() ->
    case [Git || Git <- ?GIT, filelib:is_regular(Git)] of
        [Git | _] -> {ok, Git};
        [] -> {error, no_git}
    end.

%% Every git the daemon runs ignores replace refs, hooks and an fsmonitor,
%% whatever a repository's settings say.
run(Git, Args, Ms) ->
    run(Git, Args, Ms, ?OUT_MAX).

run(Git, Args, Ms, Max) ->
    shikisha_admission:output(Git, ?HARDENED ++ [chars(Arg) || Arg <- Args], Max, Ms).

chars(Arg) when is_list(Arg) -> Arg;
chars(Arg) when is_binary(Arg) -> unicode:characters_to_list(Arg).

line(undefined) ->
    {error, git_failed};
line(Out) ->
    case string:trim(Out) of
        <<>> -> {error, git_failed};
        Line when is_binary(Line) -> {ok, Line};
        _ -> {error, git_failed}
    end.

ran(undefined) -> {error, git_failed};
ran(Out) -> {ok, Out}.
