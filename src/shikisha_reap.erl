-module(shikisha_reap).

-export([stop/1, kill/1, dropped/1, parse/1, tree/2, left/2, dropped/3]).

-define(PS, ["/bin/ps", "/usr/bin/ps"]).
-define(PS_MAX, 4194304).
-define(GRACE_MS, 2000).
-define(POLL_MS, 50).
-define(WATCH_MS, 10000).
-define(WATCH_POLL_MS, 200).

-type row() :: #{pid := non_neg_integer(), ppid := non_neg_integer(), started := binary()}.
-type tree() :: [{non_neg_integer(), binary()}].

-export_type([row/0, tree/0]).

%% A CLI and the processes under it are asked to leave together, and those
%% still there after a grace are killed. They are found while the CLI runs:
%% one it started that has already left it has another parent by then and is
%% not found. Without `ps` the CLI alone is asked, as before.
-spec stop(integer() | undefined) -> ok.
stop(OsPid) when is_integer(OsPid) ->
    case rows() of
        undefined ->
            signal("-TERM", [OsPid]);
        Rows ->
            Tree = tree(OsPid, Rows),
            ok = signal("-TERM", pids(Tree)),
            gone(Tree, erlang:monotonic_time(millisecond) + ?GRACE_MS)
    end;
stop(undefined) ->
    ok.

%% The same without the grace, for a CLI that is of no use any more.
-spec kill(integer() | undefined) -> ok.
kill(OsPid) when is_integer(OsPid) ->
    case rows() of
        undefined -> signal("-KILL", [OsPid]);
        Rows -> signal("-KILL", pids(tree(OsPid, Rows)))
    end;
kill(undefined) ->
    ok.

%% What an interrupt can leave behind: a CLI that gives up on the tool it ran
%% may leave that tool's processes to another parent. Those that were under
%% the CLI when it was interrupted and are no longer under it in the next
%% seconds are stopped as `stop/1` stops them. One that the CLI still holds,
%% such as a task it runs in the background, is left alone.
-spec dropped(integer() | undefined) -> ok.
dropped(OsPid) when is_integer(OsPid) ->
    case rows() of
        undefined ->
            ok;
        Rows ->
            case [Process || {Pid, _} = Process <- tree(OsPid, Rows), Pid =/= OsPid] of
                [] ->
                    ok;
                Under ->
                    Deadline = erlang:monotonic_time(millisecond) + ?WATCH_MS,
                    _ = spawn(fun() -> watch(OsPid, Under, Deadline) end),
                    ok
            end
    end;
dropped(undefined) ->
    ok.

%% The processes of `Under` that are still there and no longer under the CLI.
-spec dropped(integer(), tree(), [row()]) -> tree().
dropped(OsPid, Under, Rows) ->
    Held = #{Pid => true || {Pid, _} <- tree(OsPid, Rows)},
    [Process || {Pid, _} = Process <- left(Under, Rows), not is_map_key(Pid, Held)].

watch(_OsPid, [], _Deadline) ->
    ok;
watch(OsPid, Under, Deadline) ->
    case erlang:monotonic_time(millisecond) >= Deadline of
        true ->
            ok;
        false ->
            timer:sleep(?WATCH_POLL_MS),
            case rows() of
                undefined ->
                    ok;
                Rows ->
                    Dropped = dropped(OsPid, Under, Rows),
                    ok = signal("-TERM", pids(Dropped)),
                    ok = gone(Dropped, erlang:monotonic_time(millisecond) + ?GRACE_MS),
                    watch(OsPid, left(Under, Rows) -- Dropped, Deadline)
            end
    end.

%% A process is known by its pid and the time it started, so that one that
%% left and whose pid was given to another is not killed in its place. A
%% zombie has already left.
-spec parse(binary()) -> [row()].
parse(Printed) ->
    [Row || Line <- binary:split(Printed, ~"\n", [global]), Row <- row(Line)].

row(Line) ->
    Options = [{capture, all_but_first, binary}],
    case re:run(Line, ~B"^\s*(\d{1,10})\s+(\d{1,10})\s+(\S+)\s+(\S.*?)\s*$", Options) of
        {match, [Pid, Ppid, <<Stat, _/binary>>, Started]} when
            is_binary(Pid), is_binary(Ppid), is_binary(Started), Stat =/= $Z
        ->
            [#{pid => binary_to_integer(Pid), ppid => binary_to_integer(Ppid), started => Started}];
        _ ->
            []
    end.

-spec tree(integer(), [row()]) -> tree().
tree(OsPid, Rows) ->
    under([OsPid], Rows, #{}, []).

under([], _Rows, _Seen, Tree) ->
    lists:reverse(Tree);
under([Pid | Rest], Rows, Seen, Tree) when is_map_key(Pid, Seen) ->
    under(Rest, Rows, Seen, Tree);
under([Pid | Rest], Rows, Seen, Tree) ->
    Children = [Child || #{pid := Child, ppid := Parent} <- Rows, Parent =:= Pid, Child =/= Pid],
    Found = [{Pid, Started} || #{pid := P, started := Started} <- Rows, P =:= Pid],
    under(Rest ++ Children, Rows, Seen#{Pid => true}, lists:reverse(Found, Tree)).

%% The processes of a tree that are still there.
-spec left(tree(), [row()]) -> tree().
left(Tree, Rows) ->
    Live = #{{Pid, Started} => true || #{pid := Pid, started := Started} <- Rows},
    [Process || Process <- Tree, is_map_key(Process, Live)].

gone([], _Deadline) ->
    ok;
gone(Tree, Deadline) ->
    case rows() of
        undefined ->
            ok;
        Rows ->
            case {left(Tree, Rows), erlang:monotonic_time(millisecond) >= Deadline} of
                {[], _} ->
                    ok;
                {Left, true} ->
                    signal("-KILL", pids(Left));
                {Left, false} ->
                    timer:sleep(?POLL_MS),
                    gone(Left, Deadline)
            end
    end.

rows() ->
    case [Ps || Ps <- ?PS, filelib:is_regular(Ps)] of
        [Ps | _] ->
            case shikisha_admission:output(Ps, ["-A", "-o", "pid=,ppid=,stat=,lstart="], ?PS_MAX) of
                Printed when is_binary(Printed) -> parse(Printed);
                undefined -> undefined
            end;
        [] ->
            undefined
    end.

pids(Tree) ->
    [Pid || {Pid, _Started} <- Tree].

%% The `kill` of the shell, which every shell has.
signal(_Signal, []) ->
    ok;
signal(Signal, Pids) ->
    _ = os:cmd(string:join(["kill", Signal | [integer_to_list(Pid) || Pid <- Pids]], " ")),
    ok.
