-module(shikisha_sandbox).
-moduledoc """
The box an agent's commands run in (`docs/adr/0001-sandbox.md`): `bwrap`
on Linux, for pi, whose gate runs each `bash`, `write` and `edit` call in
it. The box is built from an allow list: the system and the toolchains to
read, the session's directory and a flow's own git refs and objects to
write, and no network, no `/mnt`, no `/run` and no home beyond that.

`box/3` decides, when a session's CLI is spawned, whether it gets a box and
which calls the operator's standing order lets through. `args/1` is pure.
""".

-export([box/3, args/1, check/1, git/1, real/1, safe/1, allowed/1]).

-export_type([box/0, spec/0, git/0]).

-type box() :: #{command := [string()], allow := [binary()], cwd := string()}.
-type git() :: none | {checkout, string()} | {worktree, string(), string(), string()}.
-type spec() :: #{
    home := string(),
    cwd := string(),
    git := git(),
    links := [{string(), string() | none}],
    env := [{string(), string()}],
    loaded := [string()],
    guarded := [string()]
}.

-include_lib("kernel/include/file.hrl").

-define(KINDS, [~"bash", ~"edit"]).
-define(HOPS, 40).
-define(DEPTH, 8).
-define(DIRS, 20000).

-doc """
The box of a session, or `none`: the agent is not pi, the session conducts
a flow, the config does not name pi under `sandbox`, the system is not
Linux, `bwrap` is not found, the directory is not the top of a repository
or holds another one, it is one a box must not write (`safe/1`), a file
the box mounts from it is a link, or the box failed its check. Worked out
and checked each time the CLI is spawned, from the config and the
directory as they are then.
""".
-spec box(shikisha_driver:agent(), binary(), shikisha_flow:id() | none) -> box() | none.
box(pi, Cwd, none) ->
    maybe
        #{agents := Agents} = Config ?= configured(),
        true ?= lists:member(pi, Agents),
        {unix, linux} ?= os:type(),
        {ok, Home} ?= home(),
        [$/ | _] = Bwrap ?= os:find_executable("bwrap"),
        [$/ | _] = Given ?= unicode:characters_to_list(Cwd),
        {ok, Dir} ?= real(Given),
        Git = git(Dir),
        true ?= Git =/= none,
        ok ?= alone(Dir),
        {ok, Loaded} ?= present(Dir),
        Spec = #{
            home => Home,
            cwd => Dir,
            git => Git,
            links => links(),
            env => env(Home),
            loaded => Loaded,
            guarded => guarded(Home)
        },
        ok ?= safe(Spec),
        ok = prepared(Git),
        ok ?= held(Git),
        Command = [Bwrap | args(Spec)],
        ok ?= check(Command),
        #{command => Command, allow => allowed(maps:get(allow, Config, [])), cwd => Dir}
    else
        _ -> none
    end;
box(_Agent, _Cwd, _Conductor) ->
    none.

configured() ->
    case application:get_env(shikisha, sandbox) of
        {ok, #{} = Config} -> Config;
        _ -> none
    end.

-doc "The kinds of call a standing order may name, as given in the config.".
-spec allowed(term()) -> [binary()].
allowed(Kinds) when is_list(Kinds) ->
    [Kind || Kind <- ?KINDS, lists:member(Kind, Kinds)];
allowed(_Kinds) ->
    [].

-doc """
The arguments of `bwrap` before the command, in the order it mounts them:
a later mount covers an earlier one, so what is read only inside what is
written comes after it. The environment is the spec's and nothing else.

`bwrap` reads every source again for each command, following links, so a
source the box can write is mounted only if it was there when the box was
worked out, a file or a directory and no link, and without `-try`: inside
the box it is a mount point and cannot be moved or replaced.
""".
-spec args(spec()) -> [string()].
args(#{home := Home, cwd := Cwd, git := Git, links := Links, env := Env, loaded := Loaded}) ->
    ["--ro-bind", "/usr", "/usr", "--ro-bind", "/etc", "/etc"] ++
        [Arg || {Path, Target} <- Links, Arg <- system(Path, Target)] ++
        ["--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--tmpfs", Home] ++
        [Arg || Path <- tools(), Arg <- ro(join(Home, Path))] ++
        rw(Cwd) ++
        [Arg || Name <- Loaded, Arg <- fixed(join(Cwd, Name))] ++
        repository(Git) ++
        ["--clearenv"] ++
        [Arg || {Name, Value} <- Env, Arg <- ["--setenv", Name, Value]] ++
        ["--unshare-all", "--new-session", "--die-with-parent", "--chdir", Cwd].

%% A checkout's `.git` is read only: its index and `HEAD` sit beside its
%% config and hooks, so it cannot be written in part. A worktree writes its
%% own git directory, the objects and the refs of flows; the rest of the
%% repository, and the files that say where its git directories are, stay
%% read only.
-spec repository(git()) -> [string()].
repository(none) ->
    [];
repository({checkout, Dot}) ->
    fixed(Dot);
repository({worktree, Dot, Own, Common} = Git) ->
    fixed(Dot) ++
        ro(Common) ++
        [Arg || Path <- written(Git), Arg <- rw(Path)] ++
        [Arg || Name <- pointers(), Arg <- fixed(join(Own, Name))].

%% What a worktree's commands write: the objects, the refs of flows and
%% their logs, and its own git directory, which lies under the repository's
%% and so comes last.
-spec written(git()) -> [string()].
written({worktree, _Dot, Own, Common}) ->
    [join(Common, Path) || Path <- ["objects", "refs/heads/flow", "logs/refs/heads/flow"]] ++
        [Own];
written(_Git) ->
    [].

pointers() ->
    ["gitdir", "commondir", "config.worktree"].

%% git reads a worktree's `config.worktree` when the repository asks for
%% it. It is made empty where it is missing, so that it can be mounted read
%% only and the agent cannot write it.
%% The files a worktree's box mounts from its own git directory, which the
%% box writes, are files and not links.
-spec held(git()) -> ok | {error, unsafe}.
held({worktree, Dot, Own, _Common}) ->
    Files = [Dot | [join(Own, Name) || Name <- pointers()]],
    case [File || File <- Files, kind(File) =/= regular] of
        [] -> ok;
        _ -> {error, unsafe}
    end;
held(_Git) ->
    ok.

kind(Path) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = Type}} -> Type;
        {error, enoent} -> missing;
        {error, _} -> unknown
    end.

%% The names of `loaded/0` that are in `Dir` now, or `unsafe` when one of
%% them is a link or anything but a file or a directory.
-spec present(string()) -> {ok, [string()]} | {error, unsafe}.
present(Dir) ->
    Kinds = [{Name, kind(join(Dir, Name))} || Name <- loaded()],
    case [Name || {Name, Kind} <- Kinds, Kind =/= regular, Kind =/= directory, Kind =/= missing] of
        [] -> {ok, [Name || {Name, Kind} <- Kinds, Kind =/= missing]};
        _ -> {error, unsafe}
    end.

-doc """
Whether no other repository is under `Dir`: its hooks and settings would be
written by the box and run by the operator's git there. Dependencies under
`_build`, `deps` and `node_modules` are not looked at. A tree too deep or
too large to look through is refused.
""".
-spec alone(string()) -> ok | {error, unsafe}.
alone(Dir) ->
    case below([{Dir, 0}], 0) of
        ok -> ok;
        _ -> {error, unsafe}
    end.

below([], _Seen) ->
    ok;
below(_Dirs, Seen) when Seen > ?DIRS ->
    error;
below([{_Dir, Depth} | _], _Seen) when Depth > ?DEPTH ->
    error;
below([{Dir, Depth} | Rest], Seen) ->
    case file:list_dir(Dir) of
        {ok, Names} ->
            Strings = [Name || Name <- Names, is_list(Name)],
            Nested = Depth > 0 andalso lists:member(".git", Strings),
            Dirs = [
                {join(Dir, Name), Depth + 1}
             || Name <- Strings,
                not lists:member(Name, [".git", "_build", "deps", "node_modules"]),
                kind(join(Dir, Name)) =:= directory
            ],
            case Nested orelse length(Strings) =/= length(Names) of
                true -> error;
                false -> below(Dirs ++ Rest, Seen + 1)
            end;
        {error, _} ->
            error
    end.

-spec prepared(git()) -> ok.
prepared({worktree, _Dot, Own, _Common}) ->
    _ = file:write_file(join(Own, "config.worktree"), <<>>, [exclusive]),
    ok;
prepared(_Git) ->
    ok.

-spec join(string(), string()) -> string().
join("/", Name) -> [$/ | Name];
join(Dir, Name) -> Dir ++ "/" ++ Name.

%% In the user's home, read only: the toolchains, git's own settings and the
%% rebar3 cache, which a build reads its dependencies' metadata from.
tools() ->
    [
        ".local/share/mise",
        ".local/bin",
        ".config/mise",
        ".tool-versions",
        ".gitconfig",
        ".config/git",
        ".cache/rebar3"
    ].

%% Files in the session's directory that a tool loads and runs by itself
%% later, outside the box. Read only where they exist.
loaded() ->
    [
        ".pi",
        ".claude",
        ".vibe",
        ".opencode",
        ".envrc",
        ".mise.toml",
        "mise.toml",
        ".tool-versions",
        ".mcp.json",
        "opencode.json",
        "rebar.config.script"
    ].

%% What the box's commands see of the daemon's environment.
-spec env(string()) -> [{string(), string()}].
env(Home) ->
    [{"HOME", Home}, {"REBAR_OFFLINE", "1"}] ++
        [
            {Name, Value}
         || Name <- ["PATH", "LANG", "LC_ALL", "TERM", "USER"],
            [_ | _] = Value <- [os:getenv(Name)]
        ].

%% The socket's directory, the gate, pi's own files, shikisha's config and
%% the user's runtime directory: a box never writes them or what holds
%% them, since a unix socket answers through any mount.
-spec guarded(string()) -> [string()].
guarded(Home) ->
    Given =
        [up(Path) || Path <- [setting(socket), setting(pi_gate)], Path =/= none] ++
            [join(Home, ".pi"), join(Home, ".config/shikisha")] ++
            [Runtime || [$/ | _] = Runtime <- [os:getenv("XDG_RUNTIME_DIR")]],
    [resolved(Path) || Path <- Given].

setting(Name) ->
    case application:get_env(shikisha, Name) of
        {ok, Value} when is_binary(Value) -> chars(unicode:characters_to_list(Value));
        {ok, [$/ | _] = Value} -> chars(Value);
        _ -> none
    end.

chars([$/ | _] = Path) -> Path;
chars(_) -> none.

resolved(Path) ->
    case real(Path) of
        {ok, Real} -> Real;
        error -> Path
    end.

-spec fixed(string()) -> [string()].
fixed(Path) -> ["--ro-bind", Path, Path].

-spec ro(string()) -> [string()].
ro(Path) -> ["--ro-bind-try", Path, Path].

-spec rw(string()) -> [string()].
rw(Path) -> ["--bind-try", Path, Path].

-spec system(string(), string() | none) -> [string()].
system(Path, none) -> ro(Path);
system(Path, Target) -> ["--symlink", Target, Path].

%% `/bin`, `/lib`, `/lib64` and `/sbin`: a link into `/usr` where the system
%% has one, else the directory itself, read only.
links() ->
    [{Path, target(Path)} || Path <- ["/bin", "/sbin", "/lib", "/lib64"]].

target(Path) ->
    case file:read_link(Path) of
        {ok, [_ | _] = Target} -> Target;
        _ -> none
    end.

home() ->
    case os:getenv("HOME") of
        [$/ | _] = Home -> real(Home);
        _ -> error
    end.

-doc """
Whether a box may write what the spec names: never `/`, the home directory
or a directory above it, never a toolchain the box reads, and never a
guarded path (`guarded/1`), nor a directory above or below one of those,
so that a `.git` file a session points elsewhere cannot widen the next box
beyond its own repository.
""".
-spec safe(spec()) -> ok | {error, unsafe}.
safe(#{home := Home, cwd := Cwd, git := Git, guarded := Guarded}) ->
    Kept = [join(Home, Path) || Path <- tools()] ++ Guarded,
    Unsafe = [
        Path
     || Path <- [Cwd | written(Git)],
        Path =:= "/" orelse within(Home, Path) orelse
            [Other || Other <- Kept, within(Other, Path) orelse within(Path, Other)] =/= []
    ],
    case Unsafe of
        [] -> ok;
        _ -> {error, unsafe}
    end.

%% Whether `Path` is `Dir` or under it.
-spec within(string(), string()) -> boolean().
within(Path, "/") -> lists:prefix("/", Path);
within(Path, Dir) -> Path =:= Dir orelse lists:prefix(Dir ++ "/", Path).

-doc """
Whether a box keeps out what it must: in it there is no network but
loopback, no `/mnt` (`cmd.exe` on WSL), no `/run` or `/var` (the docker and
session-bus sockets), no shikisha socket and no `WSL_INTEROP`. Runs
`/bin/sh` in the box.
""".
-spec check([string()]) -> ok | {error, term()}.
check([Bwrap | Args]) ->
    Script =
        "test ! -e /mnt && test ! -e /run/user && test ! -e /var/run "
        "&& test ! -e \"$1\" && test -z \"$WSL_INTEROP\" "
        "&& ! grep -v -e '|' -e '^ *lo:' /proc/net/dev && echo boxed",
    Socket =
        case setting(socket) of
            none -> "/nonexistent";
            Path -> Path
        end,
    case shikisha_admission:output(Bwrap, Args ++ ["--", "/bin/sh", "-c", Script, "sh", Socket]) of
        Out when is_binary(Out) ->
            case string:trim(Out) of
                ~"boxed" -> ok;
                _ -> {error, leaky}
            end;
        undefined ->
            {error, no_box}
    end.

-doc """
The git directories of a session in `Dir`, which must be a real path, read
without running `git`. A worktree's are taken only when its `.git` file,
its own git directory and the repository's agree with one another: the own
directory is `worktrees/NAME` in a `.git` directory and points back at the
`.git` file. Anything else is no repository.
""".
-spec git(string()) -> git().
git(Dir) ->
    Dot = join(Dir, ".git"),
    case file:read_link_info(Dot) of
        {ok, #file_info{type = directory}} -> {checkout, Dot};
        {ok, #file_info{type = regular}} -> worktree(Dot);
        _ -> none
    end.

worktree(Dot) ->
    maybe
        {ok, Bin} ?= file:read_file(Dot),
        {ok, Given} ?= absolute(after_prefix(Bin)),
        {ok, Own} ?= real(Given),
        {ok, Common} ?= pointed(join(Own, "commondir"), Own),
        ".git" ?= last(Common),
        true ?= Own =:= join(join(Common, "worktrees"), last(Own)),
        {ok, Dot} ?= pointed(join(Own, "gitdir"), Own),
        {worktree, Dot, Own, Common}
    else
        _ -> none
    end.

%% The real path a git file names, relative to `Base` unless absolute.
pointed(File, Base) ->
    maybe
        {ok, Bin} ?= file:read_file(File),
        [_ | _] = Path ?= unicode:characters_to_list(string:trim(Bin)),
        real(absolute_in(Path, Base))
    else
        _ -> error
    end.

absolute_in([$/ | _] = Path, _Base) -> Path;
absolute_in(Path, Base) -> join(Base, Path).

after_prefix(<<"gitdir: ", Rest/binary>>) -> Rest;
after_prefix(_) -> <<>>.

absolute(Bin) ->
    case unicode:characters_to_list(string:trim(Bin)) of
        [$/ | _] = Path -> {ok, Path};
        _ -> error
    end.

-doc """
The path with every link followed and `.` and `..` taken away, as the
kernel reads it, or `error` when part of it is missing. A link to an
absolute path starts again from `/`.
""".
-spec real(string()) -> {ok, string()} | error.
real([$/ | _] = Path) -> walk(parts(Path), "/", 0);
real(_Path) -> error.

walk(_Parts, _At, Hops) when Hops > ?HOPS -> error;
walk([], At, _Hops) ->
    {ok, At};
walk(["." | Rest], At, Hops) ->
    walk(Rest, At, Hops);
walk([".." | Rest], At, Hops) ->
    walk(Rest, up(At), Hops);
walk([Part | Rest], At, Hops) ->
    Next = join(At, Part),
    case file:read_link(Next) of
        {ok, [$/ | _] = Target} -> walk(parts(Target) ++ Rest, "/", Hops + 1);
        {ok, [_ | _] = Target} -> walk(parts(Target) ++ Rest, At, Hops + 1);
        {error, einval} -> walk(Rest, Next, Hops);
        _ -> error
    end.

-spec parts(string()) -> [string()].
parts(Path) ->
    parts(Path, [], []).

parts([], [], Acc) -> lists:reverse(Acc);
parts([], Part, Acc) -> lists:reverse([lists:reverse(Part) | Acc]);
parts([$/ | Rest], [], Acc) -> parts(Rest, [], Acc);
parts([$/ | Rest], Part, Acc) -> parts(Rest, [], [lists:reverse(Part) | Acc]);
parts([Char | Rest], Part, Acc) -> parts(Rest, [Char | Part], Acc).

-spec last(string()) -> string().
last(Path) ->
    final(parts(Path)).

-spec final([string()]) -> string().
final([]) -> "/";
final([Part]) -> Part;
final([_ | Rest]) -> final(Rest).

-spec up(string()) -> string().
up(Path) ->
    case lists:reverse(parts(Path)) of
        [_ | [_ | _] = Parts] -> rooted(lists:reverse(Parts));
        _ -> "/"
    end.

rooted([]) -> [];
rooted([Part | Rest]) -> [$/ | Part] ++ rooted(Rest).
