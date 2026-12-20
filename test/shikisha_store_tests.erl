-module(shikisha_store_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

entry() ->
    #{
        id => 3,
        cwd => ~"/home/kumiba/project",
        session_id => ~"0b1c2d3e-aaaa-bbbb-cccc-1234567890ab",
        model => ~"claude-opus-4-5[1m]",
        mode => ~"plan",
        title => ~"Räkna om summan",
        turns => 7,
        cost => 0.42
    }.

round_trip_test() ->
    Fresh = (entry())#{id := 1, session_id := undefined, model := ~"", mode := ~"", cost := 0},
    Written = iolist_to_binary(shikisha_store:encode([entry(), Fresh])),
    ?assertEqual([Fresh, entry()], shikisha_store:decode(Written)),
    ?assertEqual([], shikisha_store:decode(iolist_to_binary(shikisha_store:encode([])))).

long_title_test() ->
    Long = (entry())#{title := binary:copy(~"ö", 5000)},
    [#{title := Title}] = decode([Long]),
    ?assertEqual(binary:copy(~"ö", 200), Title).

not_a_store_test_() ->
    [
        ?_assertEqual([], shikisha_store:decode(Bytes))
     || Bytes <- [
            ~"",
            ~"not json",
            ~"[]",
            ~"{\"sessions\": 3, \"version\": 1}",
            ~"{\"sessions\": []}",
            ~"{\"sessions\": [], \"version\": 2}",
            <<"{\"sessions\": [", 255, "], \"version\": 1}">>
        ]
    ].

%% A session id and a model become arguments of `claude`, so neither may
%% start like a flag.
no_flags_test_() ->
    Flag = ~"--dangerously-skip-permissions",
    [
        ?_assertEqual([], decode([(entry())#{session_id := Flag}])),
        ?_assertEqual([], decode([(entry())#{session_id := ~"a b"}])),
        ?_assertEqual([], decode([(entry())#{session_id := ~""}])),
        ?_assertEqual([], decode([(entry())#{session_id := 7}])),
        ?_assertMatch([#{model := ~""}], decode([(entry())#{model := Flag}])),
        ?_assertMatch([#{model := ~""}], decode([(entry())#{model := 7}]))
    ].

%% The file cannot put a session in a mode an operator may not pick.
modes_test_() ->
    [
        ?_assertMatch([#{mode := ~""}], decode([(entry())#{mode := Mode}]))
     || Mode <- [~"bypassPermissions", ~"dontAsk", ~"nonsense", 4]
    ] ++
        [
            ?_assertMatch([#{mode := Mode}], decode([(entry())#{mode := Mode}]))
         || Mode <- shikisha_proto:modes()
        ].

bad_entries_test_() ->
    [
        ?_assertEqual([], decode([(entry())#{id := 0}])),
        ?_assertEqual([], decode([(entry())#{id := ~"3"}])),
        ?_assertEqual([], decode([(entry())#{cwd := 3}])),
        ?_assertEqual([], decode([maps:remove(cwd, entry())])),
        ?_assertEqual([], decode([~"entry"])),
        ?_assertMatch([#{turns := 0, cost := 0}], decode([(entry())#{turns := -1, cost := ~"1"}])),
        ?_assertMatch(
            [#{session_id := undefined, title := ~"", model := ~"", mode := ~"", turns := 0}],
            decode([maps:with([id, cwd], entry())])
        ),
        ?_assertEqual([entry()], decode([entry(), (entry())#{cwd := ~"/elsewhere"}]))
    ].

file_test() ->
    Dir = temp_dir(),
    File = shikisha_store:beside(filename:join(Dir, "sock")),
    try
        ?assertEqual(iolist_to_binary([Dir, "/sock.sessions"]), File),
        ?assertEqual([], shikisha_store:load(File)),
        ok = shikisha_store:save(File, [entry()]),
        ?assertEqual([entry()], shikisha_store:load(File)),
        ?assertEqual(8#600, access(File)),
        ok = shikisha_store:save(File, []),
        ?assertEqual([], shikisha_store:load(File)),
        ?assertEqual({ok, ["sock.sessions"]}, file:list_dir(Dir)),
        ?assertMatch({error, _}, shikisha_store:save(filename:join(File, "no"), []))
    after
        file:del_dir_r(Dir)
    end.

%% No spec, so the directory comes back untyped and fits every file function.
temp_dir() ->
    string:trim(os:cmd("mktemp -d /tmp/shikisha-store.XXXXXX")).

access(Path) ->
    {ok, #file_info{mode = Mode}} = file:read_file_info(Path),
    true = is_integer(Mode),
    Mode band 8#777.

%% What a hand-edited or damaged file can hold: any JSON value per field.
decode(Entries) ->
    Json = #{version => 1, sessions => [nulled(Entry) || Entry <- Entries]},
    shikisha_store:decode(iolist_to_binary(json:encode(Json))).

nulled(#{session_id := undefined} = Entry) -> Entry#{session_id := null};
nulled(Entry) -> Entry.
