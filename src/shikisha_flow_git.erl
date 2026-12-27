-module(shikisha_flow_git).

-export([worktree/2, diff/2, name/2]).

-define(GIT, ["/usr/bin/git", "/usr/local/bin/git", "/opt/homebrew/bin/git"]).
-define(OUT_MAX, 65536).
-define(FETCH_MS, 30000).
-define(GIT_MS, 10000).
-define(DIFF_MAX, 4194304).
-define(SYMREF, ~B"^ref: refs/heads/([A-Za-z0-9][A-Za-z0-9._/-]{0,200})\tHEAD$").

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
%% made from the latest default branch (`latest/2`), never from the branch
%% the checkout is on. The base is kept as the commit it was then. `git` is
%% run by its full path and without a shell.
-spec worktree(binary(), pos_integer()) -> {ok, tree()} | {error, term()}.
worktree(Cwd, Id) ->
    maybe
        {ok, Git} ?= git(),
        {ok, Root} ?= line(run(Git, ["-C", Cwd, "rev-parse", "--show-toplevel"], ?GIT_MS)),
        {ok, Base} ?= latest(Git, Root),
        {Path, Branch} = name(Root, Id),
        Add = ["-C", Root, "worktree", "add", "--quiet", "-b", Branch, Path, Base],
        {ok, _} ?= ran(run(Git, Add, ?GIT_MS)),
        {ok, #{root => Root, path => Path, branch => Branch, base => Base}}
    else
        {error, Reason} -> {error, Reason}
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
    Verify = ["-C", Root, "rev-parse", "--verify", "--quiet", <<Ref/binary, "^{commit}">>],
    case line(run(Git, Verify, ?GIT_MS)) of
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
