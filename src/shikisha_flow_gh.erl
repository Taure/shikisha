-module(shikisha_flow_gh).

-export([pr/1, checks/1, state/1, merge/1, classify/1, command/0]).

-define(GH_MS, 30000).
-define(MERGE_MS, 60000).
-define(OUT_MAX, 262144).
-define(NAME_BYTES, 200).
-define(PR,
    ~B"^https://github\.com/[A-Za-z0-9][A-Za-z0-9_.-]{0,99}/[A-Za-z0-9_.][A-Za-z0-9_.-]{0,99}/pull/[1-9][0-9]{0,9}\z"
).

-type checks() :: none | pending | pass | {fail, [binary()]}.
-type state() :: #{state := open | merged | closed, mergeable := yes | no | unknown}.

-export_type([checks/0, state/0]).

%% A pull request's URL as an agent wrote it, taken only in the shape gh
%% prints: it is given to `gh` as an argument, and never one that reads as
%% a flag.
-spec pr(binary()) -> {ok, binary()} | error.
pr(Url) ->
    case re:run(Url, ?PR, [{capture, none}]) of
        match -> {ok, Url};
        nomatch -> error
    end.

%% How the checks of a pull request stand, and what `gh` printed of them
%% for the flow's files. A pull request no check has reported on yet is
%% `none`.
-spec checks(binary()) -> {ok, checks(), binary()} | {error, term()}.
checks(Url) ->
    case
        pr(Url) =:= {ok, Url} andalso
            gh(["pr", "checks", Url, "--json", "name,bucket,link"], ?GH_MS)
    of
        false ->
            {error, not_a_pr};
        {ok, _Status, Out} ->
            case decoded(Out) of
                {ok, Checks} when is_list(Checks) ->
                    {ok, classify(Checks), table(Checks)};
                _ ->
                    case binary:match(Out, ~"no checks reported") of
                        nomatch -> {error, gh_failed};
                        _ -> {ok, none, <<>>}
                    end
            end;
        {error, Reason} ->
            {error, Reason}
    end.

%% Checks that failed or were cancelled fail the pull request; any still
%% running keep it pending; passed and skipped ones pass it.
-spec classify([term()]) -> checks().
classify([]) ->
    none;
classify(Checks) ->
    Buckets = [{bucket(Check), name(Check)} || Check <- Checks],
    case [Name || {Bucket, Name} <- Buckets, Bucket =:= fail] of
        [_ | _] = Failed ->
            {fail, Failed};
        [] ->
            case [pending || {pending, _} <- Buckets] of
                [] -> pass;
                _ -> pending
            end
    end.

bucket(#{~"bucket" := Bucket}) when Bucket =:= ~"pass"; Bucket =:= ~"skipping" -> pass;
bucket(#{~"bucket" := Bucket}) when Bucket =:= ~"fail"; Bucket =:= ~"cancel" -> fail;
bucket(_Check) -> pending.

name(#{~"name" := Name}) when is_binary(Name) -> line(Name);
name(_Check) -> ~"-".

table(Checks) ->
    iolist_to_binary([
        [atom_to_binary(bucket(Check)), $\t, name(Check), $\t, address(Check), $\n]
     || Check <- Checks
    ]).

address(#{~"link" := Link}) when is_binary(Link) -> line(Link);
address(_Check) -> <<>>.

-spec line(binary()) -> binary().
line(Text) ->
    case shikisha_proto:valid(Text) of
        true ->
            [First | _] = binary:split(Text, [~"\n", ~"\r", ~"\t"]),
            case unicode:characters_to_binary(string:slice(First, 0, ?NAME_BYTES)) of
                Cut when is_binary(Cut) -> Cut;
                _ -> ~"-"
            end;
        false ->
            ~"-"
    end.

%% Whether the pull request is open, merged or closed, and whether GitHub
%% would merge it as it stands: `unknown` while GitHub works it out.
-spec state(binary()) -> {ok, state()} | {error, term()}.
state(Url) ->
    maybe
        {ok, Url} ?= pr(Url),
        {ok, 0, Out} ?= gh(["pr", "view", Url, "--json", "state,mergeable"], ?GH_MS),
        {ok, #{~"state" := State, ~"mergeable" := Mergeable}} ?= decoded(Out),
        {ok, Named} ?= named(State),
        {ok, #{state => Named, mergeable => mergeable(Mergeable)}}
    else
        {ok, _Status, _Out} -> {error, gh_failed};
        {ok, _Other} -> {error, gh_failed};
        error -> {error, not_a_pr};
        {error, Reason} -> {error, Reason}
    end.

mergeable(~"MERGEABLE") -> yes;
mergeable(~"CONFLICTING") -> no;
mergeable(_Mergeable) -> unknown.

named(~"OPEN") -> {ok, open};
named(~"MERGED") -> {ok, merged};
named(~"CLOSED") -> {ok, closed};
named(_State) -> {error, gh_failed}.

%% Squash-merges the pull request and deletes its branch on the remote.
%% `gh` runs from `/`, so it touches no local checkout.
-spec merge(binary()) -> ok | {error, binary()}.
merge(Url) ->
    case
        pr(Url) =:= {ok, Url} andalso
            gh(["pr", "merge", Url, "--squash", "--delete-branch"], ?MERGE_MS)
    of
        false -> {error, ~"not a pull request of github.com"};
        {ok, 0, _Out} -> ok;
        {ok, _Status, Out} -> {error, Out};
        {error, _Reason} -> {error, ~"gh could not be run"}
    end.

decoded(Out) ->
    try json:decode(Out) of
        Json -> {ok, Json}
    catch
        error:_ -> error
    end.

gh(Args, Ms) ->
    case command() of
        {ok, [Gh | Fixed]} ->
            case
                shikisha_admission:exited(Gh, Fixed ++ [chars(Arg) || Arg <- Args], ?OUT_MAX, Ms)
            of
                {ok, Status, Out} -> {ok, Status, Out};
                undefined -> {error, gh_failed}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

%% `gh` by its full path, found where the daemon's PATH finds it, or the
%% command the `gh_cmd` setting gives.
-spec command() -> {ok, [string()]} | {error, no_gh}.
command() ->
    case application:get_env(shikisha, gh_cmd, ["gh"]) of
        [Name | Fixed] when is_list(Name) ->
            case os:find_executable([Char || Char <- Name, is_integer(Char)]) of
                false -> {error, no_gh};
                Gh -> {ok, [Gh | [chars(Arg) || Arg <- Fixed]]}
            end;
        _ ->
            {error, no_gh}
    end.

chars(Arg) when is_list(Arg) -> [Char || Char <- Arg, is_integer(Char)];
chars(Arg) when is_binary(Arg) ->
    case unicode:characters_to_list(Arg) of
        List when is_list(List) -> List;
        _ -> []
    end;
chars(_Arg) ->
    [].
