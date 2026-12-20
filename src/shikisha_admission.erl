-module(shikisha_admission).

-export([check/1, free_mb/0, parse/1, pages/1]).

-type load() :: #{
    live := non_neg_integer(),
    max := non_neg_integer(),
    free_mb := non_neg_integer() | undefined,
    min_free_mb := non_neg_integer()
}.
-type refusal() :: {at_capacity, non_neg_integer()} | {low_memory, non_neg_integer()}.

-export_type([load/0, refusal/0]).

-spec check(load()) -> ok | {error, refusal()}.
check(#{live := Live, max := Max}) when Live >= Max ->
    {error, {at_capacity, Max}};
check(#{free_mb := Free, min_free_mb := Min}) when is_integer(Free), Free < Min ->
    {error, {low_memory, Free}};
check(#{}) ->
    ok.

%% The memory a new process could have: what Linux calls available, and on
%% macOS the pages that are free or given back when asked for.
-spec free_mb() -> non_neg_integer() | undefined.
free_mb() ->
    case os:type() of
        {unix, darwin} ->
            case unicode:characters_to_binary(os:cmd("vm_stat")) of
                Stat when is_binary(Stat) -> pages(Stat);
                _ -> undefined
            end;
        _ ->
            case file:read_file("/proc/meminfo") of
                {ok, Meminfo} -> parse(Meminfo);
                {error, _} -> undefined
            end
    end.

-spec parse(binary()) -> non_neg_integer() | undefined.
parse(Meminfo) ->
    case re:run(Meminfo, ~B"MemAvailable:\s+(\d+) kB", [{capture, all_but_first, binary}]) of
        {match, [Kb]} when is_binary(Kb) -> binary_to_integer(Kb) div 1024;
        _ -> undefined
    end.

%% The output of `vm_stat`.
-spec pages(binary()) -> non_neg_integer() | undefined.
pages(Stat) ->
    Counts = [
        counted(Stat, Pattern)
     || Pattern <- [
            ~B"page size of (\d+) bytes",
            ~B"Pages free:\s+(\d+)\.",
            ~B"Pages inactive:\s+(\d+)\.",
            ~B"Pages speculative:\s+(\d+)\."
        ]
    ],
    case Counts of
        [Size, Free, Inactive, Speculative] when
            is_integer(Size), is_integer(Free), is_integer(Inactive), is_integer(Speculative)
        ->
            (Free + Inactive + Speculative) * Size div (1 bsl 20);
        _ ->
            undefined
    end.

counted(Text, Pattern) ->
    case re:run(Text, Pattern, [{capture, all_but_first, binary}]) of
        {match, [Digits]} when is_binary(Digits) -> binary_to_integer(Digits);
        _ -> undefined
    end.
