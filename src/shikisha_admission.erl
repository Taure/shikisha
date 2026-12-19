-module(shikisha_admission).

-export([check/1, free_mb/0, parse/1]).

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

-spec free_mb() -> non_neg_integer() | undefined.
free_mb() ->
    case file:read_file("/proc/meminfo") of
        {ok, Meminfo} -> parse(Meminfo);
        {error, _} -> undefined
    end.

-spec parse(binary()) -> non_neg_integer() | undefined.
parse(Meminfo) ->
    case re:run(Meminfo, ~B"MemAvailable:\s+(\d+) kB", [{capture, all_but_first, binary}]) of
        {match, [Kb]} when is_binary(Kb) -> binary_to_integer(Kb) div 1024;
        _ -> undefined
    end.
