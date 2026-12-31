-module(shikisha_store_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

entry() ->
    #{
        id => 3,
        agent => claude,
        cwd => ~"/home/kumiba/project",
        session_id => ~"0b1c2d3e-aaaa-bbbb-cccc-1234567890ab",
        model => ~"claude-opus-4-5[1m]",
        mode => ~"plan",
        title => ~"Räkna om summan",
        turns => 7,
        cost => 0.42,
        tokens => 0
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
        ?_assertEqual([], decode([(entry())#{session_id := ~"abc\n"}])),
        ?_assertMatch([#{model := ~""}], decode([(entry())#{model := ~"haiku\n"}])),
        ?_assertMatch([#{model := ~""}], decode([(entry())#{model := Flag}])),
        ?_assertMatch([#{model := ~""}], decode([(entry())#{model := 7}]))
    ].

%% A saved model of an agent other than claude is kept only while it is
%% among the models listed for that agent.
models_test() ->
    Other = (entry())#{agent := opencode, session_id := ~"ses_1", mode := ~""},
    ?assertMatch([#{model := ~""}], decode([Other#{model := ~"berget/flash"}])),
    application:set_env(shikisha, models, #{opencode => [~"berget/flash"]}),
    try
        ?assertMatch([#{model := ~"berget/flash"}], decode([Other#{model := ~"berget/flash"}])),
        ?assertMatch([#{model := ~""}], decode([Other#{model := ~"opencode/free"}])),
        ?assertMatch([#{model := ~""}], decode([Other#{model := ~"OpenCode"}]))
    after
        application:unset_env(shikisha, models)
    end.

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

%% The agent of a session is a name in the file until it is matched. A file
%% from before there were other agents names none, and an agent with no
%% modes to pick from gets none from the file either.
agents_test_() ->
    Other = (entry())#{agent := opencode, session_id := ~"ses_1:a/b", mode := ~"", model := ~""},
    [
        ?_assertEqual([Other], decode([Other])),
        ?_assertEqual([entry()], decode([maps:remove(agent, entry())])),
        ?_assertEqual([], decode([(entry())#{agent := ~"nobody"}])),
        ?_assertEqual([], decode([(entry())#{agent := 7}])),
        ?_assertEqual([], decode([(entry())#{agent := null}])),
        ?_assertEqual([Other], decode([Other#{mode := ~"plan"}])),
        ?_assertEqual([Other], decode([Other#{mode := ~"auto-approve"}])),
        ?_assertEqual(
            [Other#{agent := vibe, mode := ~"ask"}],
            decode([Other#{agent := vibe, mode := ~"ask"}])
        ),
        ?_assertEqual(
            [Other#{agent := vibe}], decode([Other#{agent := vibe, mode := ~"auto-approve"}])
        ),
        ?_assertEqual(
            [Other#{agent := vibe, mode := ~"smart-approve"}],
            decode([Other#{agent := vibe, mode := ~"smart-approve"}])
        ),
        ?_assertEqual([], decode([Other#{session_id := ~"with space"}])),
        ?_assertEqual([], decode([Other#{session_id := binary:copy(~"x", 257)}])),
        ?_assertEqual([], decode([Other#{session_id := <<"a", 7, "b">>}])),
        %% What another agent takes as a string, `claude` takes as an argument.
        ?_assertEqual([], decode([(entry())#{session_id := ~"ses_1:a/b"}]))
    ].

%% The check a driver makes of a session id before the session keeps it.
opaque_test_() ->
    [
        ?_assert(shikisha_store:opaque(~"ses_1:a/b")),
        ?_assert(shikisha_store:opaque(binary:copy(~"x", 256))),
        ?_assertNot(shikisha_store:opaque(~"")),
        ?_assertNot(shikisha_store:opaque(~"with space")),
        ?_assertNot(shikisha_store:opaque(~"line\n")),
        ?_assertNot(shikisha_store:opaque(binary:copy(~"x", 257))),
        ?_assertNot(shikisha_store:opaque(undefined)),
        ?_assertNot(shikisha_store:opaque(7))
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
            [
                #{
                    agent := claude,
                    session_id := undefined,
                    title := ~"",
                    model := ~"",
                    mode := ~"",
                    turns := 0
                }
            ],
            decode([maps:with([id, cwd], entry())])
        ),
        ?_assertEqual([entry()], decode([entry(), (entry())#{cwd := ~"/elsewhere"}]))
    ].

file_test() ->
    Dir = temp_dir(),
    File = shikisha_store:beside(filename:join(Dir, "sock")),
    try
        ?assertEqual(iolist_to_binary([Dir, "/sock.sessions"]), File),
        ?assertEqual({ok, []}, shikisha_store:load(File)),
        ok = shikisha_store:save(File, [entry()]),
        ?assertEqual({ok, [entry()]}, shikisha_store:load(File)),
        ?assertEqual(8#600, access(File)),
        ok = shikisha_store:save(File, []),
        ?assertEqual({ok, []}, shikisha_store:load(File)),
        ?assertEqual({ok, ["sock.sessions"]}, file:list_dir(Dir)),
        ?assertMatch({error, _}, shikisha_store:save(filename:join(File, "no"), []))
    after
        file:del_dir_r(Dir)
    end.

%% What is there and is not a sessions file is an error, so that nothing
%% writes an empty one over it. Only a regular file is opened at all.
unreadable_test() ->
    Dir = temp_dir(),
    File = shikisha_store:beside(filename:join(Dir, "sock")),
    try
        ok = file:write_file(File, ~"{\"version\":2,\"sessions\":[]}"),
        ?assertEqual({error, not_a_sessions_file}, shikisha_store:load(File)),
        ok = file:write_file(File, binary:copy(~" ", (1 bsl 20) + 1)),
        ?assertEqual({error, not_a_sessions_file}, shikisha_store:load(File)),
        ok = file:delete(File),
        ok = file:make_symlink("/dev/zero", File),
        ?assertEqual({error, not_a_sessions_file}, shikisha_store:load(File)),
        ok = file:delete(File),
        ok = file:make_dir(File),
        ?assertEqual({error, not_a_sessions_file}, shikisha_store:load(File))
    after
        file:del_dir_r(Dir)
    end.

%% A temporary file someone left, or planted as a link, is not written through.
leftover_test() ->
    Dir = temp_dir(),
    File = shikisha_store:beside(filename:join(Dir, "sock")),
    Target = filename:join(Dir, "target"),
    try
        ok = file:write_file(Target, ~"untouched"),
        ok = file:make_symlink(Target, <<File/binary, ".tmp">>),
        ok = shikisha_store:save(File, [entry()]),
        ?assertEqual({ok, ~"untouched"}, file:read_file(Target)),
        ?assertEqual({ok, [entry()]}, shikisha_store:load(File))
    after
        file:del_dir_r(Dir)
    end.

%% A number from the file is shown and added to.
numbers_test_() ->
    Huge = 1 bsl 2000,
    [
        ?_assertMatch(
            [#{turns := 0, cost := 0}], decode([(entry())#{turns := Huge, cost := Huge}])
        ),
        ?_assertMatch([#{cost := 0}], decode([(entry())#{cost := 1.0e300}])),
        ?_assertMatch([#{turns := 0, cost := 0}], decode([(entry())#{turns := -1, cost := -0.5}])),
        ?_assertEqual([], decode([(entry())#{id := Huge}])),
        ?_assertEqual([entry()], decode([entry()]))
    ].

many_test() ->
    Entries = [(entry())#{id := Id} || Id <- lists:seq(1, 100)],
    ?assertEqual(lists:sublist(Entries, 64), decode(Entries)).

%% One character can be any number of bytes.
heavy_title_test() ->
    Heavy = <<"a", (binary:copy(<<16#301/utf8>>, 5000))/binary, "bc">>,
    [#{title := Title}] = decode([(entry())#{title := Heavy}]),
    ?assert(byte_size(Title) =< 800),
    Flags = binary:copy(<<16#1F1F8/utf8, 16#1F1EA/utf8>>, 300),
    [#{title := Cut}] = decode([(entry())#{title := Flags}]),
    ?assertEqual(binary:copy(<<16#1F1F8/utf8, 16#1F1EA/utf8>>, 100), Cut).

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

%% The directory a flow gave its session to read is kept where it is an
%% absolute path of text, and left out otherwise.
inputs_test() ->
    Given = (entry())#{inputs => ~"/s/flows/x"},
    ?assertEqual(
        [Given], shikisha_store:decode(iolist_to_binary(shikisha_store:encode([Given])))
    ),
    [
        ?assertEqual([entry()], decode([(entry())#{inputs => Bad}]))
     || Bad <- [~"flows/x", <<>>, 4, null, [~"/s"], binary:copy(~"/x", 2049)]
    ].

%% The flow that owns a session and the one it conducts are kept where they
%% are flow ids, and left out otherwise.
flows_test() ->
    Marked = (entry())#{owner => 4, conductor => 9},
    ?assertEqual(
        [Marked], shikisha_store:decode(iolist_to_binary(shikisha_store:encode([Marked])))
    ),
    [
        ?assertEqual([entry()], decode([(entry())#{owner => Bad, conductor => Bad}]))
     || Bad <- [0, -1, 1 bsl 40, ~"4", 4.0, null]
    ].

%% Only an explicit quota marker survives the sessions file. A malformed
%% marker invalidates the file rather than restoring the session as ordinary.
quota_test() ->
    Marked = (entry())#{quota => true},
    ?assertEqual(
        [Marked], shikisha_store:decode(iolist_to_binary(shikisha_store:encode([Marked])))
    ),
    [
        ?assertEqual([], decode([(entry())#{quota => Bad}]))
     || Bad <- [false, ~"true", 1, 0, null, #{}, []]
    ].
