-module(shikisha_flow_git).

-export([worktree/2, diff/2, name/2]).

-define(GIT, ["/usr/bin/git", "/usr/local/bin/git", "/opt/homebrew/bin/git"]).
-define(OUT_MAX, 65536).
-define(FETCH_MS, 30000).
-define(GIT_MS, 10000).
-define(DIFF_MAX, 4194304).

-type tree() :: #{root := binary(), path := binary(), branch := binary(), base := binary()}.

-export_type([tree/0]).

%% What the branch in `Cwd` changed since `Base`, committed or not.
-spec diff(binary(), binary()) -> {ok, binary()} | {error, term()}.
diff(Cwd, Base) ->
    maybe
        {ok, Git} ?= git(),
        ran(
            shikisha_admission:output(
                Git,
                ["-C", chars(Cwd), "diff", "--no-color", "--no-ext-diff", chars(Base)],
                ?DIFF_MAX,
                ?GIT_MS
            )
        )
    end.

%% A new worktree beside the repository `Cwd` is in, on a branch of its own
%% made from the remote's default branch after a fetch, or from HEAD when
%% there is no remote. The base is kept as the commit it was then. `git` is run by its full path and without a shell.
-spec worktree(binary(), pos_integer()) -> {ok, tree()} | {error, term()}.
worktree(Cwd, Id) ->
    maybe
        {ok, Git} ?= git(),
        {ok, Root} ?= line(run(Git, ["-C", Cwd, "rev-parse", "--show-toplevel"], ?GIT_MS)),
        _ = run(Git, ["-C", Root, "fetch", "--quiet", "origin"], ?FETCH_MS),
        {ok, Base} ?=
            line(run(Git, ["-C", Root, "rev-parse", "--verify", base(Git, Root)], ?GIT_MS)),
        {Path, Branch} = name(Root, Id),
        Add = ["-C", Root, "worktree", "add", "--quiet", "-b", Branch, Path, Base],
        {ok, _} ?= ran(run(Git, Add, ?GIT_MS)),
        {ok, #{root => Root, path => Path, branch => Branch, base => Base}}
    else
        {error, Reason} -> {error, Reason}
    end.

%% The directory and branch of flow `Id` of a repository at `Root`, named by
%% the time as well so that a later daemon's flow with the same id gets new
%% ones.
-spec name(binary(), pos_integer()) -> {binary(), binary()}.
name(Root, Id) ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:universal_time(),
    Stamp = iolist_to_binary(
        io_lib:format("~4..0B~2..0B~2..0B-~2..0B~2..0B~2..0B-~B", [Y, Mo, D, H, Mi, S, Id])
    ),
    Path = <<Root/binary, "-flow-", Stamp/binary>>,
    {Path, <<"flow/", Stamp/binary>>}.

git() ->
    case [Git || Git <- ?GIT, filelib:is_regular(Git)] of
        [Git | _] -> {ok, Git};
        [] -> {error, no_git}
    end.

base(Git, Root) ->
    case line(run(Git, ["-C", Root, "rev-parse", "--abbrev-ref", "origin/HEAD"], ?GIT_MS)) of
        {ok, <<"origin/", _/binary>> = Remote} -> Remote;
        _ -> ~"HEAD"
    end.

run(Git, Args, Ms) ->
    shikisha_admission:output(Git, [chars(Arg) || Arg <- Args], ?OUT_MAX, Ms).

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
