-module(shikisha_reap_tests).

-include_lib("eunit/include/eunit.hrl").

%% As procps on Linux and `ps` on macOS print it.
parse_test() ->
    Printed = iolist_to_binary([
        ~"    1     0 Ss   Tue Dec 22 13:56:21 2026\n",
        ~"  200     1 S    Tue Dec 22 13:56:22 2026  \n",
        ~"  201   200 Z    Tue Dec 22 13:56:23 2026\n",
        ~"  202   200 R+   Wed Dec 23 06:49:01 2026\n",
        ~"not a row\n",
        ~"\n"
    ]),
    ?assertEqual(
        [
            #{pid => 1, ppid => 0, started => ~"Tue Dec 22 13:56:21 2026"},
            #{pid => 200, ppid => 1, started => ~"Tue Dec 22 13:56:22 2026"},
            #{pid => 202, ppid => 200, started => ~"Wed Dec 23 06:49:01 2026"}
        ],
        shikisha_reap:parse(Printed)
    ).

tree_test() ->
    Rows = [
        row(1, 0),
        row(10, 1),
        row(11, 10),
        row(12, 11),
        row(13, 10),
        row(20, 1),
        row(21, 20)
    ],
    ?assertEqual([10, 11, 13, 12], pids(shikisha_reap:tree(10, Rows))),
    ?assertEqual([12], pids(shikisha_reap:tree(12, Rows))),
    ?assertEqual([], shikisha_reap:tree(99, Rows)).

%% A row that is its own parent, as pid 0 is on macOS, ends the walk.
own_parent_test() ->
    ?assertEqual([0, 1], pids(shikisha_reap:tree(0, [row(0, 0), row(1, 0)]))).

%% A pid that was given to another process is not the one that was found.
left_test() ->
    Tree = [{10, ~"a"}, {11, ~"a"}, {12, ~"a"}],
    Rows = [row(10, 1), #{pid => 11, ppid => 1, started => ~"b"}],
    ?assertEqual([{10, ~"a"}], shikisha_reap:left(Tree, Rows)).

%% Under the CLI at the interrupt and no longer under it: dropped. Still under
%% it, gone, or another process with the pid: not.
dropped_test() ->
    Under = [{11, ~"a"}, {12, ~"a"}, {13, ~"a"}, {14, ~"a"}],
    Rows = [
        row(10, 1),
        row(11, 10),
        row(12, 1),
        #{pid => 14, ppid => 1, started => ~"b"}
    ],
    ?assertEqual([{12, ~"a"}], shikisha_reap:dropped(10, Under, Rows)),
    ?assertEqual(
        [{11, ~"a"}, {12, ~"a"}], shikisha_reap:dropped(10, Under, [row(11, 1), row(12, 1)])
    ).

stop_test() ->
    Port = open_port({spawn_executable, "/bin/sh"}, [
        {args, ["-c", "trap '' TERM; sleep 300 & sleep 300"]}
    ]),
    {os_pid, Sh} = erlang:port_info(Port, os_pid),
    true = is_integer(Sh),
    timer:sleep(200),
    Started = shikisha_reap:tree(Sh, rows()),
    ?assert(length(Started) >= 2),
    ok = shikisha_reap:stop(Sh),
    ?assertEqual([], shikisha_reap:left(Started, rows())),
    try
        port_close(Port)
    catch
        error:badarg -> true
    end.

stop_gone_test() ->
    ?assertEqual(ok, shikisha_reap:stop(undefined)),
    ?assertEqual(ok, shikisha_reap:kill(undefined)),
    ?assertEqual(ok, shikisha_reap:stop(999999999)).

row(Pid, Ppid) ->
    #{pid => Pid, ppid => Ppid, started => ~"a"}.

pids(Tree) ->
    [Pid || {Pid, _} <- Tree].

rows() ->
    Printed = shikisha_admission:output(
        "/bin/ps", ["-A", "-o", "pid=,ppid=,stat=,lstart="], 4194304
    ),
    true = is_binary(Printed),
    shikisha_reap:parse(Printed).
