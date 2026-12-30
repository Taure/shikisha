-module(shikisha_sandbox).
-moduledoc """
The box an agent's commands run in (`docs/adr/0001-sandbox.md`): `bwrap`
on Linux, for pi, whose gate runs each `bash` call in it. The box is built
from an allow list: the system and the toolchains to read, the session's
directory and its git directories to write, and no network, no `/mnt`, no
`/run` and no home beyond that.

`box/3` decides, when a session's CLI is spawned, whether it gets a box and
which calls the operator's standing order lets through. `args/1` is pure.
""".

-export([box/3, args/1, check/1, git/1, allowed/1]).

-export_type([box/0, spec/0]).

-type box() :: #{command := [string()], allow := [binary()], cwd := string()}.
-type spec() :: #{
    home := string(),
    cwd := string(),
    git := [string()],
    links := [{string(), string()}]
}.

-include_lib("kernel/include/file.hrl").

-define(KINDS, [~"bash", ~"edit"]).

-doc """
The box of a session, or `none`: the agent is not pi, the session conducts
a flow, the config does not name pi under `sandbox`, the system is not
Linux, `bwrap` is not found, or the box failed its check. Worked out each
time the CLI is spawned, from the config as it is then.
""".
-spec box(shikisha_driver:agent(), binary(), shikisha_flow:id() | none) -> box() | none.
box(pi, Cwd, none) ->
    maybe
        #{agents := Agents} = Config ?= configured(),
        true ?= lists:member(pi, Agents),
        {unix, linux} ?= os:type(),
        {ok, Home} ?= home(),
        [$/ | _] = Bwrap ?= os:find_executable("bwrap"),
        Dir = [$/ | _] ?= unicode:characters_to_list(Cwd),
        Spec = #{home => Home, cwd => Dir, git => git(Dir), links => links()},
        ok ?= checked(Bwrap, Spec#{cwd := "/tmp", git := []}),
        #{
            command => [Bwrap | args(Spec)],
            allow => allowed(maps:get(allow, Config, [])),
            cwd => Dir
        }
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
written comes after it.
""".
-spec args(spec()) -> [string()].
args(#{home := Home, cwd := Cwd, git := Git, links := Links}) ->
    ["--ro-bind", "/usr", "/usr", "--ro-bind", "/etc", "/etc"] ++
        [Arg || {Path, Target} <- Links, Arg <- system(Path, Target)] ++
        ["--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--tmpfs", Home] ++
        [Arg || Path <- tools(), Arg <- ro(join(Home, Path))] ++
        rw(Cwd) ++
        [Arg || Dir <- Git, Arg <- rw(Dir)] ++
        [Arg || Dir <- Git, Name <- guarded(), Arg <- ro(join(Dir, Name))] ++
        [
            "--unshare-all",
            "--new-session",
            "--die-with-parent",
            "--unsetenv",
            "WSL_INTEROP",
            "--setenv",
            "REBAR_OFFLINE",
            "1",
            "--chdir",
            Cwd
        ].

-spec join(string(), string()) -> string().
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

%% What runs when the operator uses git outside the box: the settings
%% (`core.hooksPath`, `core.fsmonitor`) and the hooks.
guarded() ->
    ["config", "config.worktree", "hooks"].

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
        [$/ | _] = Home -> {ok, Home};
        _ -> error
    end.

%% The check runs once a daemon, the first time a box is wanted.
checked(Bwrap, Spec) ->
    case persistent_term:get({?MODULE, checked}, unknown) of
        unknown ->
            Result = check([Bwrap | args(Spec)]),
            persistent_term:put({?MODULE, checked}, Result),
            Result;
        Known ->
            Known
    end.

-doc """
Whether a box keeps out what it must: in it there is no network but
loopback, no `/mnt` (`cmd.exe` on WSL), no `/run` or `/var` (the docker and
session-bus sockets), and no `WSL_INTEROP`. Runs `/bin/sh` in the box.
""".
-spec check([string()]) -> ok | {error, term()}.
check([Bwrap | Args]) ->
    Script =
        "test ! -e /mnt && test ! -e /run/user && test ! -e /var/run "
        "&& test -z \"$WSL_INTEROP\" "
        "&& ! grep -v -e '|' -e '^ *lo:' /proc/net/dev && echo boxed",
    case shikisha_admission:output(Bwrap, Args ++ ["--", "/bin/sh", "-c", Script]) of
        Out when is_binary(Out) ->
            case string:trim(Out) of
                ~"boxed" -> ok;
                _ -> {error, leaky}
            end;
        undefined ->
            {error, no_box}
    end.

-doc """
The git directories a session in `Dir` writes: for a worktree its own and
the repository's, read from the `.git` file without running `git`; for a
checkout its `.git`. None outside a repository.
""".
-spec git(string()) -> [string()].
git(Dir) ->
    Dot = join(Dir, ".git"),
    case file:read_link_info(Dot) of
        {ok, #file_info{type = directory}} -> [Dot];
        {ok, #file_info{type = regular}} -> worktree(Dot);
        _ -> []
    end.

worktree(Dot) ->
    maybe
        {ok, Bin} ?= file:read_file(Dot),
        {ok, Own} ?= absolute(after_prefix(Bin)),
        {ok, Common} ?= file:read_file(join(Own, "commondir")),
        {ok, Shared} ?= absolute(Common, Own),
        [Own, Shared]
    else
        _ -> []
    end.

after_prefix(<<"gitdir: ", Rest/binary>>) -> Rest;
after_prefix(_) -> <<>>.

absolute(Bin) ->
    case unicode:characters_to_list(string:trim(Bin)) of
        [$/ | _] = Path -> {ok, Path};
        _ -> error
    end.

absolute(Bin, Base) ->
    case unicode:characters_to_list(string:trim(Bin)) of
        [_ | _] = Path -> {ok, normal(filename:absname(Path, Base))};
        _ -> error
    end.

normal(Path) ->
    filename:join(normal(filename:split(Path), [])).

normal([], Acc) -> lists:reverse(Acc);
normal([".." | Rest], [_ | Acc]) -> normal(Rest, Acc);
normal(["." | Rest], Acc) -> normal(Rest, Acc);
normal([Part | Rest], Acc) -> normal(Rest, [Part | Acc]).
