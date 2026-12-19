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

free_mb_test() ->
    case filelib:is_file("/proc/meminfo") of
        true -> ?assert(is_integer(shikisha_admission:free_mb()));
        false -> ?assertEqual(undefined, shikisha_admission:free_mb())
    end.
