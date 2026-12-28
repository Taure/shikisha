-module(shikisha_admission).

-export([
    check/1,
    setting/2,
    free_mb/0,
    parse/1,
    pages/1,
    output/2, output/3, output/4,
    exited/4, exited/5
]).

-define(VM_STAT, "/usr/bin/vm_stat").
-define(OUTPUT_MAX, 8192).
-define(OUTPUT_MS, 2000).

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

%% A limit as the environment gives it: a whole number of at least `Least`,
%% spaces around it allowed. A variable set to nothing counts as unset.
-spec setting(string() | false, non_neg_integer()) -> {ok, non_neg_integer()} | unset | invalid.
setting(false, _Least) ->
    unset;
setting(Text, Least) ->
    case string:trim(Text) of
        [] -> unset;
        Trimmed -> whole(string:to_integer(Trimmed), Least)
    end.

whole({Value, []}, Least) when is_integer(Value), Value >= Least -> {ok, Value};
whole(_Parsed, _Least) -> invalid.

%% The memory a new process could have: what Linux calls available, and on
%% macOS the pages that are free, purgeable or backed by a file. An inactive
%% page of a program is not among them: it is compressed or swapped out
%% before another program has it.
-spec free_mb() -> non_neg_integer() | undefined.
free_mb() ->
    case os:type() of
        {unix, darwin} ->
            case output(?VM_STAT, []) of
                undefined -> undefined;
                Stat -> pages(Stat)
            end;
        {unix, linux} ->
            case file:read_file("/proc/meminfo") of
                {ok, Meminfo} -> parse(Meminfo);
                {error, _} -> undefined
            end;
        _ ->
            undefined
    end.

%% What a program prints. It is named by its full path and started without
%% a shell, so nothing found through PATH or in the daemon's directory runs
%% in its place. One that prints too much or takes too long is killed.
-spec output(file:filename(), [string()]) -> binary() | undefined.
output(Program, Args) ->
    output(Program, Args, ?OUTPUT_MAX).

-spec output(file:filename(), [string()], pos_integer()) -> binary() | undefined.
output(Program, Args, Max) ->
    run(Program, Args, Max, ?OUTPUT_MS, []).

%% With a time limit of its own, for a program that may reach the network,
%% and with what it writes to stderr read as output: `git` writes its
%% errors there, and the daemon's stderr may be a terminal.
-spec output(file:filename(), [string()], pos_integer(), pos_integer()) -> binary() | undefined.
output(Program, Args, Max, Ms) ->
    run(Program, Args, Max, Ms, [stderr_to_stdout]).

%% As `output/4`, with the exit status whatever it is, and run from `/`:
%% for a program whose failure says something, and that must not take the
%% daemon's directory for a repository of its own.
-spec exited(file:filename(), [string()], pos_integer(), pos_integer()) ->
    {ok, non_neg_integer(), binary()} | undefined.
exited(Program, Args, Max, Ms) ->
    exited(Program, Args, Max, Ms, "/").

%% As `exited/4`, run from `Dir`, for a program that reads the repository
%% it runs in.
-spec exited(file:filename(), [string()], pos_integer(), pos_integer(), file:filename()) ->
    {ok, non_neg_integer(), binary()} | undefined.
exited(Program, Args, Max, Ms, Dir) ->
    case started(Program, Args, Max, Ms, [stderr_to_stdout, {cd, Dir}]) of
        {Status, Printed} -> {ok, Status, Printed};
        undefined -> undefined
    end.

run(Program, Args, Max, Ms, Extra) ->
    case started(Program, Args, Max, Ms, Extra) of
        {0, Printed} -> Printed;
        _ -> undefined
    end.

started(Program, Args, Max, Ms, Extra) ->
    case filename:pathtype(Program) of
        absolute ->
            Opts = [{args, Args}, binary, exit_status, in | Extra],
            try open_port({spawn_executable, Program}, Opts) of
                Port ->
                    %% A caller that traps exits is not told that the port closed.
                    true = unlink(Port),
                    printed(Port, <<>>, Max, erlang:monotonic_time(millisecond) + Ms)
            catch
                error:_ -> undefined
            end;
        _ ->
            undefined
    end.

printed(Port, Printed, Max, _Deadline) when byte_size(Printed) > Max ->
    closed(Port);
printed(Port, Printed, Max, Deadline) ->
    receive
        {Port, {data, Data}} -> printed(Port, <<Printed/binary, Data/binary>>, Max, Deadline);
        {Port, {exit_status, Status}} when is_integer(Status), Status >= 0 -> {Status, Printed}
    after left(Deadline) -> closed(Port)
    end.

%% Closing the port only closes the pipe: a program that waits on something
%% else would stay.
closed(Port) ->
    _ =
        case erlang:port_info(Port, os_pid) of
            {os_pid, OsPid} when is_integer(OsPid) -> os:cmd("kill -9 " ++ integer_to_list(OsPid));
            _ -> []
        end,
    try
        port_close(Port)
    catch
        error:badarg -> true
    end,
    flushed(Port).

flushed(Port) ->
    receive
        {Port, _} -> flushed(Port)
    after 0 -> undefined
    end.

-spec left(integer()) -> non_neg_integer().
left(Deadline) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        Ms when Ms > 0 -> Ms;
        _ -> 0
    end.

-spec parse(binary()) -> non_neg_integer() | undefined.
parse(Meminfo) ->
    case re:run(Meminfo, ~B"MemAvailable:\s+(\d{1,15}) kB", [{capture, all_but_first, binary}]) of
        {match, [Kb]} when is_binary(Kb) -> binary_to_integer(Kb) div 1024;
        _ -> undefined
    end.

%% The output of `vm_stat`.
-spec pages(binary()) -> non_neg_integer() | undefined.
pages(Stat) ->
    Counts = [
        counted(Stat, Pattern)
     || Pattern <- [
            ~B"page size of (\d{1,15}) bytes",
            ~B"Pages free:\s+(\d{1,15})\.",
            ~B"Pages purgeable:\s+(\d{1,15})\.",
            ~B"File-backed pages:\s+(\d{1,15})\."
        ]
    ],
    case Counts of
        [Size, Free, Purgeable, Files] when
            is_integer(Size), is_integer(Free), is_integer(Purgeable), is_integer(Files)
        ->
            (Free + Purgeable + Files) * Size div (1 bsl 20);
        _ ->
            undefined
    end.

counted(Text, Pattern) ->
    case re:run(Text, Pattern, [{capture, all_but_first, binary}]) of
        {match, [Digits]} when is_binary(Digits) -> binary_to_integer(Digits);
        _ -> undefined
    end.
