-module(shikisha_orders).
-moduledoc """
Standing orders: rules in the config under which a flow goes on without the
operator at its gates (`docs/adr/0002-standing-orders.md`).

    "orders": [
      {"name": "own-tools", "repos": ["/home/me/src/shikisha"],
       "kinds": ["build", "task"], "sizes": ["small"], "until": "2027-01-06",
       "protect": ["src/shikisha_conn.erl", "src/shikisha_sandbox.erl"]}
    ]

An order covers a build of one of its repositories, kinds and sizes until
the end of its `until` day (UTC), which is at most 30 days after the config
was read. A `task` in `kinds` means a conductor's task in those
repositories starts as a build, so that it is reviewed, and that build is
covered; `build` covers the builds the operator starts. Under an order:

- a build whose review ends with the reviewer's own `HIGHEST` line saying
  `none`, `low` or `medium` and `VERDICT: ACCEPT`, and whose commit changes
  at most 25 paths in a diff of at most 128 KB, none protected, is
  approved at once: the branch is pushed and the pull request opened;
- once that pull request's checks are green, it is merged after the veto
  window (`veto_minutes`, 15 by default), unless the operator holds the
  flow meanwhile, or the order's `acts` is `["ship"]` alone.

`only` keeps an order to changes whose every path is inside its rules.
Where several orders cover a flow, the first of the config that takes the
change acts.

Protected whatever the order says, compared without case: every path with
a part that starts with `.` (`.github/`, `.claude/`, `.envrc`, ...), every
file a tool loads by itself (`rebar.config`, `rebar.config.script`,
`rebar.lock`, `mise*.toml`, `opencode.json(c)`, `*.app.src`, `CLAUDE.md`,
`CLAUDE.local.md`, `AGENTS.md` and all of `shikisha_sandbox:loaded/0`)
wherever it is, and `docs/adr/`, `_checkouts/`, `_build/` and `deps/`. `protect` adds paths: a file, or a directory and all under
it. Pure: the config, the clock, the review and the paths come in as
arguments.
""".

-export([decode/2, current/0, covers/3, protected/2, inside/2, highest/2, cleared/1, small/2]).

-define(MAX_ORDERS, 16).
-define(MAX_DAYS, 30).
-define(DAY, 86400).
-define(NAME_MAX, 64).
-define(PATH_MAX, 4096).
-define(PROTECT_MAX, 64).
-define(MAX_PATHS, 25).
-define(VETO_MINUTES, 15).
-define(VETO_MAX, 1440).
-define(MAX_DIFF, 131072).
-define(ALWAYS, [~"docs/adr/", ~"_checkouts/", ~"_build/", ~"deps/"]).
-define(ANYWHERE, [
    ~"claude.md",
    ~"claude.local.md",
    ~"agents.md",
    ~"rebar.config",
    ~"rebar.config.script",
    ~"rebar.lock",
    ~"mise.toml",
    ~"opencode.json",
    ~"opencode.jsonc"
]).

-type order() :: #{
    name := binary(),
    repos := [binary()],
    kinds := [build | task],
    sizes := [shikisha_config:size()],
    until := integer(),
    protect := [binary()],
    acts := [act()],
    veto := pos_integer(),
    only := [binary()]
}.
%% `ship` approves an accepted build, so that its branch is pushed and its
%% pull request opened; `merge` merges a pull request the order shipped.
-type act() :: ship | merge.
-type severity() :: none | low | medium | high | critical | unknown.

-export_type([order/0, severity/0]).

-doc """
The orders of the config's `orders` list read at `Now` (seconds), and the
names of those left out: a field missing or wrong, a repository that is no
absolute path, an `until` that has passed or is more than 30 days away.
""".
-spec decode(json:decode_value(), integer()) -> {[order()], [binary()]}.
decode(null, _Now) ->
    {[], []};
decode(List, Now) when is_list(List), length(List) =< ?MAX_ORDERS ->
    Read = [{Json, safe(Json, Now)} || Json <- List],
    {[O || {_, {ok, O}} <- Read], [skipped(J) || {J, error} <- Read]};
decode(_Json, _Now) ->
    {[], [~"orders"]}.

safe(Json, Now) ->
    try
        order(Json, Now)
    catch
        error:_ -> error
    end.

skipped(#{~"name" := Name}) when is_binary(Name) ->
    case name(Name) of
        true -> <<"orders: ", Name/binary>>;
        false -> ~"orders"
    end;
skipped(_) ->
    ~"orders".

order(
    #{
        ~"name" := Name,
        ~"repos" := Repos,
        ~"kinds" := Kinds,
        ~"until" := Until
    } = Json,
    Now
) when
    is_binary(Name), is_list(Repos), is_list(Kinds), is_binary(Until)
->
    Sizes = maps:get(~"sizes", Json, [~"small"]),
    Protect = maps:get(~"protect", Json, []),
    Only = maps:get(~"only", Json, []),
    Minutes = maps:get(~"veto_minutes", Json, ?VETO_MINUTES),
    maybe
        true ?= is_list(Sizes),
        {ok, Acts} ?= all(fun act/1, maps:get(~"acts", Json, [~"ship", ~"merge"])),
        true ?= lists:member(ship, Acts),
        true ?= is_integer(Minutes) andalso Minutes >= 1 andalso Minutes =< ?VETO_MAX,
        true ?= is_list(Only) andalso length(Only) =< ?PROTECT_MAX,
        true ?= lists:all(fun relative/1, Only),
        true ?= name(Name),
        {ok, Ends} ?= until(Until),
        true ?= Ends > Now andalso Ends =< Now + (?MAX_DAYS + 1) * ?DAY,
        true ?= Repos =/= [] andalso lists:all(fun absolute/1, Repos),
        {ok, Ks} ?= all(fun kind/1, Kinds),
        {ok, Ss} ?= all(fun shikisha_config:sized/1, Sizes),
        true ?= is_list(Protect) andalso length(Protect) =< ?PROTECT_MAX,
        true ?= lists:all(fun relative/1, Protect),
        {ok, #{
            name => Name,
            repos => [normal(R) || R <- Repos, is_binary(R)],
            kinds => lists:usort(Ks),
            sizes => lists:usort(Ss),
            until => Ends,
            protect => [P || P <- Protect, is_binary(P)],
            acts => lists:usort(Acts),
            veto => Minutes * 60000,
            only => [P || P <- Only, is_binary(P)]
        }}
    else
        _ -> error
    end;
order(_Json, _Now) ->
    error.

name(Name) ->
    Name =/= <<>> andalso byte_size(Name) =< ?NAME_MAX andalso
        lists:all(
            fun(C) ->
                (C >= $a andalso C =< $z) orelse (C >= $0 andalso C =< $9) orelse C =:= $- orelse
                    C =:= $_
            end,
            binary_to_list(Name)
        ).

%% The end of the day `YYYY-MM-DD`, UTC, in seconds.
until(<<Y:4/binary, $-, M:2/binary, $-, D:2/binary>>) ->
    try {binary_to_integer(Y), binary_to_integer(M), binary_to_integer(D)} of
        {Year, Month, Day} = Date when Year >= 2000 ->
            case calendar:valid_date(Date) of
                true ->
                    {ok,
                        calendar:datetime_to_gregorian_seconds({{Year, Month, Day}, {0, 0, 0}}) -
                            62167219200 + ?DAY};
                false ->
                    error
            end;
        _ ->
            error
    catch
        error:badarg -> error
    end;
until(_) ->
    error.

absolute(<<$/, _/binary>> = P) ->
    byte_size(P) =< ?PATH_MAX andalso shikisha_proto:valid(P) andalso
        not lists:member(~"..", filename:split(P));
absolute(_) ->
    false.

%% A path as git names it, a trailing `/` for a directory: no part empty,
%% `.` or `..`, and nothing a glob would read, since none is expanded.
relative(P) when is_binary(P), P =/= <<>>, byte_size(P) =< ?PATH_MAX ->
    Parts =
        case binary:split(P, ~"/", [global]) of
            [_, _ | _] = Split ->
                case lists:last(Split) of
                    <<>> -> lists:droplast(Split);
                    _ -> Split
                end;
            Split ->
                Split
        end,
    shikisha_proto:valid(P) andalso
        binary:match(P, [~"*", ~"?", ~"[", <<$\\>>]) =:= nomatch andalso
        not lists:any(fun(Part) -> lists:member(Part, [<<>>, ~".", ~".."]) end, Parts);
relative(_) ->
    false.

normal(Path) ->
    case string:trim(Path, trailing, "/") of
        <<>> -> ~"/";
        Trimmed when is_binary(Trimmed) -> Trimmed
    end.

act(~"ship") -> {ok, ship};
act(~"merge") -> {ok, merge};
act(_) -> error.

kind(~"build") -> {ok, build};
kind(~"task") -> {ok, task};
kind(_) -> error.

-spec all(fun((term()) -> {ok, T} | error), list()) -> {ok, [T]} | error.
all(Read, List) ->
    Read2 = [Read(X) || X <- List],
    case [V || {ok, V} <- Read2] of
        Vs when length(Vs) =:= length(List), Vs =/= [] -> {ok, Vs};
        _ -> error
    end.

-doc "The orders the config gave the daemon, as `shikisha_config` keeps them.".
-spec current() -> [order()].
current() ->
    case application:get_env(shikisha, orders) of
        {ok, L} when is_list(L) -> lists:filtermap(fun kept/1, L);
        _ -> []
    end.

kept(
    #{
        name := N,
        repos := R,
        kinds := K,
        sizes := S,
        until := U,
        protect := P,
        acts := A,
        veto := V,
        only := O
    }
) when
    is_binary(N),
    is_list(R),
    is_list(K),
    is_list(S),
    is_integer(U),
    is_list(P),
    is_list(A),
    is_integer(V),
    V > 0,
    is_list(O)
->
    {true, #{
        name => N,
        repos => [X || X <- R, is_binary(X)],
        kinds => [X || X <- K, X =:= build orelse X =:= task],
        sizes => [X || X <- S, X =:= small orelse X =:= medium orelse X =:= large],
        until => U,
        protect => [X || X <- P, is_binary(X)],
        acts => [X || X <- A, X =:= ship orelse X =:= merge],
        veto => V,
        only => [X || X <- O, is_binary(X)]
    }};
kept(_) ->
    false.

-doc """
The orders that cover a flow of `Kind` and `Size` for the repository `Repo`
(its main checkout, as git names it) at `Now`, in the config's order.
""".
-spec covers([order()], #{kind := atom(), size := term(), repo := binary()}, integer()) ->
    [order()].
covers(Orders, #{kind := Kind, size := Size, repo := Repo}, Now) ->
    Given = normal(Repo),
    [
        O
     || #{repos := Repos, kinds := Kinds, sizes := Sizes, until := Until} = O <- Orders,
        Now < Until,
        lists:member(Kind, Kinds),
        lists:member(Size, Sizes),
        lists:member(Given, Repos)
    ].

-doc """
Whether every one of `Paths` is inside the order's `only` rules, a file or
a directory each, compared as `protected/2` compares; an order without
`only` takes any path.
""".
-spec inside([binary()], order()) -> boolean().
inside(_Paths, #{only := []}) ->
    true;
inside(Paths, #{only := Only}) ->
    Rules = [folded(R) || R <- Only],
    lists:all(fun(P) -> lists:any(fun(R) -> under(folded(P), R) end, Rules) end, Paths).

-doc "The first of `Paths` (as git names them) the order protects, or `none`.".
-spec protected([binary()], order()) -> {ok, binary()} | none.
protected(Paths, #{protect := Extra}) ->
    Rules = [folded(R) || R <- ?ALWAYS ++ Extra],
    case [P || P <- Paths, guarded(folded(P), Rules)] of
        [First | _] -> {ok, First};
        [] -> none
    end.

%% Compared as a checkout that does not tell case apart would write it.
folded(Path) ->
    case unicode:characters_to_nfkc_binary(Path) of
        Nfkc when is_binary(Nfkc) ->
            case string:casefold(Nfkc) of
                Folded when is_binary(Folded) -> Folded;
                _ -> Path
            end;
        _ ->
            Path
    end.

guarded(Path, Rules) ->
    Parts = binary:split(Path, ~"/", [global]),
    Base = lists:last(Parts),
    Loaded = [folded(unicode:characters_to_binary(L)) || L <- shikisha_sandbox:loaded()],
    lists:any(fun dotted/1, Parts) orelse
        lists:any(fun(Part) -> lists:member(Part, Loaded) end, Parts) orelse
        lists:member(Base, ?ANYWHERE) orelse suffix(Base, ~".app.src") orelse
        (prefix(Base, ~"mise") andalso suffix(Base, ~".toml")) orelse
        lists:any(fun(Rule) -> under(Path, Rule) end, Rules).

dotted(<<$., _/binary>>) -> true;
dotted(_) -> false.

prefix(Bin, Prefix) ->
    binary:longest_common_prefix([Bin, Prefix]) =:= byte_size(Prefix).

suffix(Bin, Suffix) ->
    byte_size(Bin) >= byte_size(Suffix) andalso
        binary:part(Bin, byte_size(Bin), -byte_size(Suffix)) =:= Suffix.

%% A rule names a file, or a directory with all under it.
under(Path, Rule) ->
    Dir =
        case suffix(Rule, ~"/") of
            true -> Rule;
            false -> <<Rule/binary, "/">>
        end,
    Path =:= Rule orelse Path =:= binary:part(Dir, 0, byte_size(Dir) - 1) orelse
        binary:longest_common_prefix([Path, Dir]) =:= byte_size(Dir).

-doc """
Whether a change is small enough for an order to act on without the
operator: at most 25 paths, and a diff of at most 128 KB, which a reviewer
reads whole.
""".
-spec small([binary()], non_neg_integer()) -> boolean().
small(Paths, DiffBytes) ->
    length(Paths) =< ?MAX_PATHS andalso DiffBytes =< ?MAX_DIFF.

-doc """
The most severe finding a review owns to. The line before its verdict line
must be `HIGHEST <Nonce>: <severity>`, with the nonce only the reviewer's
prompt carried, so that a review another agent wrote clears nothing. Any
finding tagged `[CRITICAL]` or `[HIGH]` makes it that. `unknown` without
such a line.
""".
-spec highest(binary(), binary()) -> severity().
highest(Review, Nonce) when is_binary(Review), is_binary(Nonce), byte_size(Nonce) >= 8 ->
    Lines = [
        L
     || Raw <- binary:split(folded_case(Review), [~"\n", ~"\r\n"], [global]),
        L <- [trimmed(Raw)],
        L =/= <<>>
    ],
    Mark = <<"HIGHEST ", Nonce/binary, ": ">>,
    Said =
        case lists:reverse(Lines) of
            [<<"VERDICT: ", _/binary>>, <<Mark:(byte_size(Mark))/binary, S/binary>> | _] ->
                severity(string:lowercase(trimmed(S)));
            _ ->
                unknown
        end,
    Tagged = [tag(L) || L <- Lines],
    case {lists:member(critical, Tagged), lists:member(high, Tagged)} of
        {true, _} -> critical;
        {false, true} when Said =/= critical -> high;
        _ -> Said
    end;
highest(_Review, _Nonce) ->
    unknown.

%% Fullwidth and other compatibility forms read as the plain ones, so that
%% `［HIGH］` is a tag.
folded_case(Review) ->
    case unicode:characters_to_nfkc_binary(Review) of
        Nfkc when is_binary(Nfkc) -> Nfkc;
        _ -> <<>>
    end.

trimmed(Bin) ->
    case string:trim(Bin) of
        T when is_binary(T) -> T;
        _ -> <<>>
    end.

severity(~"none") -> none;
severity(~"low") -> low;
severity(~"medium") -> medium;
severity(~"high") -> high;
severity(~"critical") -> critical;
severity(_) -> unknown.

tag(Line) ->
    Upper =
        case string:uppercase(Line) of
            U when is_binary(U) -> binary:replace(U, [~" ", ~"\t"], <<>>, [global]);
            _ -> <<>>
        end,
    case {binary:match(Upper, ~"[CRITICAL]"), binary:match(Upper, ~"[HIGH]")} of
        {{_, _}, _} -> critical;
        {nomatch, {_, _}} -> high;
        _ -> none
    end.

-doc "Whether a review's highest finding lets an order act.".
-spec cleared(severity()) -> boolean().
cleared(none) -> true;
cleared(low) -> true;
cleared(medium) -> true;
cleared(_) -> false.
