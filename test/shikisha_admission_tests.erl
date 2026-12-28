-module(shikisha_admission_tests).

-include_lib("eunit/include/eunit.hrl").

check_test() ->
    Load = #{live => 1, max => 2, free_mb => 4000, min_free_mb => 1500},
    ?assertEqual(ok, shikisha_admission:check(Load)),
    ?assertEqual({error, {at_capacity, 2}}, shikisha_admission:check(Load#{live := 2})),
    ?assertEqual({error, {at_capacity, 2}}, shikisha_admission:check(Load#{live := 3})),
    ?assertEqual({error, {low_memory, 1499}}, shikisha_admission:check(Load#{free_mb := 1499})),
    ?assertEqual(ok, shikisha_admission:check(Load#{free_mb := 1500})),
    ?assertEqual(ok, shikisha_admission:check(Load#{free_mb := undefined})).

capacity_first_test() ->
    Load = #{live => 2, max => 2, free_mb => 10, min_free_mb => 1500},
    ?assertEqual({error, {at_capacity, 2}}, shikisha_admission:check(Load)).

parse_test() ->
    Meminfo = ~"MemTotal:       14313444 kB\nMemFree:  100 kB\nMemAvailable:   11600000 kB\n",
    ?assertEqual(11328, shikisha_admission:parse(Meminfo)),
    ?assertEqual(undefined, shikisha_admission:parse(~"MemTotal: 1 kB\n")).

pages_test() ->
    Stat =
        ~"""
    Mach Virtual Memory Statistics: (page size of 16384 bytes)
    Pages free:                               10000.
    Pages active:                            300000.
    Pages inactive:                          250000.
    Pages speculative:                         2500.
    Pages wired down:                        100000.
    Pages purgeable:                           5000.
    "Translation faults":                 943383746.
    File-backed pages:                       200000.
    Anonymous pages:                         380000.
    """,
    ?assertEqual(3359, shikisha_admission:pages(Stat)),
    ?assertEqual(undefined, shikisha_admission:pages(~"Pages free:   10000.\n")),
    ?assertEqual(undefined, shikisha_admission:pages(<<>>)).

%% A count too long to be one is not read: no number is built from it.
pages_bounded_test() ->
    Long = binary:copy(~"9", 16),
    Stat = <<
        "(page size of 16384 bytes)\nPages free: ",
        Long/binary,
        ".\nPages purgeable: 1.\nFile-backed pages: 1.\n"
    >>,
    ?assertEqual(undefined, shikisha_admission:pages(Stat)),
    ?assertEqual(undefined, shikisha_admission:parse(<<"MemAvailable: ", Long/binary, " kB\n">>)).

output_test() ->
    ?assertEqual(~"\n", shikisha_admission:output("/bin/echo", [])),
    ?assertEqual(~"a b\n", shikisha_admission:output("/bin/echo", ["a", "b"])),
    ?assertEqual(undefined, shikisha_admission:output("/usr/bin/false", [])),
    ?assertEqual(undefined, shikisha_admission:output("/no/such/program", [])).

exited_test() ->
    ?assertEqual({ok, 0, ~"/\n"}, shikisha_admission:exited("/bin/pwd", [], 64, 2000)),
    ?assertEqual({ok, 1, <<>>}, shikisha_admission:exited("/usr/bin/false", [], 64, 2000)),
    ?assertEqual(undefined, shikisha_admission:exited("/bin/echo", ["abcd"], 2, 2000)),
    ?assertEqual(undefined, shikisha_admission:exited("/no/such/program", [], 64, 2000)),
    ?assertEqual(undefined, shikisha_admission:exited("false", [], 64, 2000)),
    ?assertEqual(
        {ok, 0, ~"/usr\n"}, shikisha_admission:exited("/bin/pwd", ["-P"], 64, 2000, "/usr")
    ),
    ?assertNotMatch(
        {ok, 0, _}, shikisha_admission:exited("/bin/pwd", [], 64, 2000, "/no/such/dir")
    ).

output_max_test() ->
    ?assertEqual(~"abc\n", shikisha_admission:output("/bin/echo", ["abc"], 4)),
    ?assertEqual(undefined, shikisha_admission:output("/bin/echo", ["abcd"], 4)).

%% A program that may reach the network has a time limit of its own, and
%% what it writes to stderr is read, never left to the daemon's terminal.
output_limit_test_() ->
    {timeout, 20, fun() ->
        ?assertEqual(<<>>, shikisha_admission:output("/bin/sleep", ["2.5"], 16, 4000)),
        ?assertEqual(undefined, shikisha_admission:output("/bin/sleep", ["2.5"], 16, 500)),
        ?assertEqual(
            ~"oops\n", shikisha_admission:output("/bin/sh", ["-c", "echo oops >&2"], 16, 1000)
        )
    end}.

%% A name that is not a full path would be looked for in the directory the
%% daemon runs in, which is wherever its first console was started.
output_full_path_test() ->
    {ok, Here} = file:get_cwd(),
    Planted = Here ++ "/shikisha-planted",
    ok = file:write_file(Planted, ~"#!/bin/sh\necho planted\n"),
    ok = file:change_mode(Planted, 8#700),
    try
        ?assertEqual(~"planted\n", shikisha_admission:output(Planted, [])),
        ?assertEqual(undefined, shikisha_admission:output("shikisha-planted", [])),
        ?assertEqual(undefined, shikisha_admission:output("./shikisha-planted", []))
    after
        file:delete(Planted)
    end.

%% A program that never stops printing is closed, and leaves nothing behind
%% in the mailbox of the process that asked, also when that one traps exits.
output_bounded_test() ->
    Trapped = process_flag(trap_exit, true),
    try
        ?assertEqual(undefined, shikisha_admission:output("/usr/bin/yes", [])),
        ?assertEqual(~"\n", shikisha_admission:output("/bin/echo", [])),
        ?assertEqual(
            none,
            receive
                Message -> Message
            after 100 -> none
            end
        )
    after
        process_flag(trap_exit, Trapped)
    end.

%% A program that prints nothing and never ends is killed, not left behind.
output_hung_test_() ->
    {timeout, 20, fun() ->
        Mark = "174" ++ integer_to_list(erlang:unique_integer([positive])),
        Started = erlang:monotonic_time(millisecond),
        ?assertEqual(undefined, shikisha_admission:output("/bin/sleep", [Mark])),
        ?assert(erlang:monotonic_time(millisecond) - Started < 10000),
        ?assertEqual([], os:cmd("pgrep -f 'sleep " ++ Mark ++ "$'"))
    end}.

%% Linux and macOS are the systems shikisha runs on, and on both it knows.
free_mb_test() ->
    case {os:type(), filelib:is_file("/proc/meminfo")} of
        {{unix, darwin}, _} -> ?assert(is_integer(shikisha_admission:free_mb()));
        {{unix, linux}, true} -> ?assert(is_integer(shikisha_admission:free_mb()));
        _ -> ?assertEqual(undefined, shikisha_admission:free_mb())
    end.

setting_test_() ->
    [
        ?_assertEqual(Expected, shikisha_admission:setting(Text, Least))
     || {Text, Least, Expected} <- [
            {false, 1, unset},
            {"6", 1, {ok, 6}},
            {" 6\n", 1, {ok, 6}},
            {"0", 0, {ok, 0}},
            {"0", 1, invalid},
            {"-1", 0, invalid},
            {"6x", 1, invalid},
            {"6.5", 1, invalid},
            {"", 1, unset},
            {" \n", 1, unset},
            {"six", 1, invalid}
        ]
    ].
