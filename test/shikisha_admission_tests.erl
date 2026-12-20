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
    Stat = <<
        "Mach Virtual Memory Statistics: (page size of 16384 bytes)\n"
        "Pages free:                               10000.\n"
        "Pages active:                            300000.\n"
        "Pages inactive:                          200000.\n"
        "Pages speculative:                         5000.\n"
        "Pages wired down:                        100000.\n"
    >>,
    ?assertEqual(3359, shikisha_admission:pages(Stat)),
    ?assertEqual(undefined, shikisha_admission:pages(~"Pages free:   10000.\n")),
    ?assertEqual(undefined, shikisha_admission:pages(~"vm_stat: command not found\n")),
    ?assertEqual(undefined, shikisha_admission:pages(<<>>)).

%% Linux and macOS are the systems shikisha runs on, and on both it knows.
free_mb_test() ->
    case {os:type(), filelib:is_file("/proc/meminfo")} of
        {{unix, darwin}, _} -> ?assert(is_integer(shikisha_admission:free_mb()));
        {_, true} -> ?assert(is_integer(shikisha_admission:free_mb()));
        {_, false} -> ?assertEqual(undefined, shikisha_admission:free_mb())
    end.
