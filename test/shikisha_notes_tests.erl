-module(shikisha_notes_tests).

-include_lib("eunit/include/eunit.hrl").

notes_test_() ->
    {foreach, fun setup/0, fun cleanup/1, [
        fun rules/1,
        fun remember_forget/1,
        fun bounds/1,
        fun memory/1
    ]}.

setup() ->
    Dir = filename:join(
        filename:basedir(user_cache, "shikisha-tests"),
        integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_path(Dir),
    Was = os:getenv("SHIKISHA_CONFIG"),
    true = os:putenv("SHIKISHA_CONFIG", lists:flatten(io_lib:format("~ts/config.json", [Dir]))),
    {Dir, Was}.

cleanup({Dir, Was}) ->
    case Was of
        false -> os:unsetenv("SHIKISHA_CONFIG");
        _ -> os:putenv("SHIKISHA_CONFIG", Was)
    end,
    file:del_dir_r(Dir).

rules({Dir, _}) ->
    File = filename:join(Dir, "conductor.md"),
    fun() ->
        ?assertEqual(<<>>, shikisha_notes:rules()),
        ok = file:write_file(File, ~"\nmerge when green\n\n"),
        ?assertEqual(~"merge when green", shikisha_notes:rules()),
        ok = file:write_file(File, binary:copy(~"x", 8193)),
        ?assertEqual(<<>>, shikisha_notes:rules()),
        ok = file:write_file(File, <<"a", 0, 255>>),
        ?assertEqual(<<>>, shikisha_notes:rules())
    end.

remember_forget({Dir, _}) ->
    fun() ->
        ?assertEqual([], shikisha_notes:list()),
        ok = shikisha_notes:remember(~"  run shikisha flows first  "),
        ok = shikisha_notes:remember(~"kura releases from main\nand this line is dropped"),
        ?assertEqual(
            [~"run shikisha flows first", ~"kura releases from main"], shikisha_notes:list()
        ),
        {ok, Written} = file:read_file(filename:join(Dir, "notes.md")),
        ?assertEqual(~"- run shikisha flows first\n- kura releases from main\n", Written),
        ?assertEqual({error, not_found}, shikisha_notes:forget(3)),
        ok = shikisha_notes:forget(1),
        ?assertEqual([~"kura releases from main"], shikisha_notes:list()),
        %% A note the operator wrote by hand counts as well.
        ok = file:write_file(filename:join(Dir, "notes.md"), ~"plain line\n\n- marked\n"),
        ?assertEqual([~"plain line", ~"marked"], shikisha_notes:list())
    end.

bounds(_) ->
    fun() ->
        ?assertEqual({error, invalid_text}, shikisha_notes:remember(~"   ")),
        ?assertEqual({error, invalid_text}, shikisha_notes:remember(<<255>>)),
        ?assertEqual({error, too_long}, shikisha_notes:remember(binary:copy(~"x", 301))),
        [ok = shikisha_notes:remember(integer_to_binary(N)) || N <- lists:seq(1, 50)],
        ?assertEqual({error, full}, shikisha_notes:remember(~"one more")),
        ?assertEqual(50, length(shikisha_notes:list()))
    end.

memory({Dir, _}) ->
    fun() ->
        Empty = iolist_to_binary(shikisha_notes:memory()),
        ?assertEqual(nomatch, binary:match(Empty, ~"standing rules")),
        ?assertNotEqual(nomatch, binary:match(Empty, ~"remember tool")),
        ok = file:write_file(filename:join(Dir, "conductor.md"), ~"British English"),
        ok = shikisha_notes:remember(~"asobi merges need admin"),
        Full = iolist_to_binary(shikisha_notes:memory()),
        ?assertNotEqual(
            nomatch, binary:match(Full, ~"The operator's standing rules:\n\nBritish English")
        ),
        ?assertNotEqual(nomatch, binary:match(Full, ~"- asobi merges need admin\n"))
    end.
