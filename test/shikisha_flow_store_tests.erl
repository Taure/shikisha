-module(shikisha_flow_store_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

waiting_test_() ->
    Json = json_entry(waiting(1)),
    #{~"held" := Held} = Json,
    Decode = fun(Entry) -> [Id || #{id := Id} <- shikisha_flow_store:decode(file([Entry]))] end,
    [
        ?_assertEqual(
            [waiting(1)],
            shikisha_flow_store:decode(iolist_to_binary(shikisha_flow_store:encode([waiting(1)])))
        ),
        %% A file from before steps were held.
        ?_assertEqual([1], Decode(maps:remove(~"held", good(1)))),
        ?_assertEqual([], Decode(maps:remove(~"held", Json))),
        ?_assertEqual([], Decode(Json#{~"held" => null})),
        ?_assertEqual([], Decode((good(1))#{~"held" => Held})),
        ?_assertEqual([], Decode(Json#{~"held" => Held#{~"state" => ~"at_gate"}})),
        ?_assertEqual([], Decode(Json#{~"held" => Held#{~"role" => ~"sparring"}})),
        ?_assertEqual([], Decode(Json#{~"held" => Held#{~"file" => ~"/elsewhere/review-1.md"}})),
        ?_assertEqual([], Decode(Json#{~"held" => Held#{~"prompt" => 7}}))
    ].

round_trip_test() ->
    Task = (entry(3))#{
        kind := task, state := at_gate, reason := ready, step := none, sessions := #{author => 3}
    },
    Landing = (entry(4))#{
        state := landing,
        reason := shipped,
        step := none,
        sessions := #{},
        pr := ~"https://github.com/o/r/pull/1"
    },
    Pushing = (entry(5))#{state := pushing, reason := approved, step := none, shown := ~"89abcdef"},
    Fallback = (entry(6))#{
        state := at_gate,
        reason := quota_exhausted,
        fallback := quota,
        agents := #{author => vibe, reviewer => vibe},
        models := #{
            author => ~"mistral-5-0-flash",
            reviewer => ~"mistral-5-0-flash"
        },
        step := none,
        sessions := #{}
    },
    Entries = [
        Pushing,
        Fallback,
        entry(2),
        (entry(1))#{step := none, from := 5, base := none, branch := none},
        Task,
        Landing
    ],
    Decoded = shikisha_flow_store:decode(iolist_to_binary(shikisha_flow_store:encode(Entries))),
    ?assertEqual(lists:sort(Entries), lists:sort(Decoded)).

%% A flow saved before flows had a directory of their own keeps its files
%% in the one in its worktree; one of its own is an absolute path.
home_test() ->
    Decode = fun(Json) -> shikisha_flow_store:decode(file([Json])) end,
    ?assertMatch([#{home := ~"/s/flows/x"}], Decode(good(1))),
    ?assertMatch(
        [#{home := ~"/w/.shikisha/flows/x"}], Decode(maps:remove(~"home", good(1)))
    ),
    ?assertEqual([], Decode((good(1))#{~"home" => ~"flows/x"})),
    ?assertEqual([], Decode((good(1))#{~"home" => 7})).

%% A file from before flows had models and sizes runs each role on its
%% agent's own model; a model no longer listed for its agent is left out,
%% and a size outside the closed set makes no flow.
models_test() ->
    _ = application:load(shikisha),
    Decode = fun(Json) -> shikisha_flow_store:decode(file([Json])) end,
    Old = maps:without([~"models", ~"size"], good(1)),
    ?assertMatch([#{models := #{author := <<>>, reviewer := <<>>}, size := none}], Decode(Old)),
    ?assertMatch([#{fallback := none}], Decode(maps:remove(~"fallback", good(1)))),
    Given = (good(1))#{~"models" => #{~"author" => ~"berget/glm", ~"reviewer" => ~"mistral-large"}},
    ?assertMatch([#{models := #{author := <<>>, reviewer := <<>>}}], Decode(Given)),
    ok = application:set_env(shikisha, models, #{opencode => [~"berget/glm"]}),
    try
        ?assertMatch([#{models := #{author := ~"berget/glm", reviewer := <<>>}}], Decode(Given))
    after
        application:unset_env(shikisha, models)
    end,
    Marked = (good(1))#{
        ~"fallback" => ~"quota",
        ~"agents" => #{~"author" => ~"vibe", ~"reviewer" => ~"vibe"},
        ~"models" => #{
            ~"author" => ~"mistral-5-0-flash",
            ~"reviewer" => ~"mistral-5-0-flash"
        }
    },
    ?assertMatch(
        [
            #{
                fallback := quota,
                models := #{
                    author := ~"mistral-5-0-flash",
                    reviewer := ~"mistral-5-0-flash"
                }
            }
        ],
        Decode(Marked)
    ),
    ?assertMatch([#{size := large}], Decode((good(1))#{~"size" => ~"large"})),
    ?assertEqual([], Decode((good(1))#{~"size" => ~"huge"})).

%% A saved mode is kept only when the actual role and the driver's modes
%% still accept it; old entries without modes get none, and a conductor's
%% mode is checked by conductor rules in both slots.
modes_test() ->
    _ = application:load(shikisha),
    Decode = fun(Json) -> shikisha_flow_store:decode(file([Json])) end,
    ?assertMatch([#{modes := #{}}], Decode(maps:without([~"modes"], good(1)))),
    Vibe = (good(1))#{~"agents" => #{~"author" => ~"vibe", ~"reviewer" => ~"vibe"}},
    Claude = (good(1))#{~"agents" => #{~"author" => ~"claude", ~"reviewer" => ~"claude"}},
    ?assertMatch(
        [#{modes := #{author := ~"smart-approve"}}],
        Decode(Vibe#{~"modes" => #{~"author" => ~"smart-approve"}})
    ),
    ?assertMatch(
        [#{modes := #{reviewer := ~"ask"}}],
        Decode((good(1))#{~"modes" => #{~"reviewer" => ~"ask"}})
    ),
    ?assertMatch(
        [#{modes := #{author := ~"auto", reviewer := ~"default"}}],
        Decode(Claude#{~"modes" => #{~"author" => ~"auto", ~"reviewer" => ~"default"}})
    ),
    Bad = [
        Vibe#{~"modes" => #{~"reviewer" => ~"smart-approve"}},
        Claude#{~"modes" => #{~"reviewer" => ~"auto"}},
        Claude#{~"modes" => #{~"author" => ~"plan"}},
        Claude#{~"modes" => #{~"reviewer" => ~"plan"}},
        (good(1))#{
            ~"modes" => #{~"reviewer" => ~"ask"},
            ~"agents" => #{~"author" => ~"opencode", ~"reviewer" => ~"claude"}
        },
        Vibe#{~"modes" => #{~"author" => ~"smart-approve", ~"other" => ~"ask"}},
        Vibe#{~"modes" => ~"ask"},
        Vibe#{~"modes" => #{~"author" => 7}}
    ],
    ?assertEqual([], lists:append([Decode(One) || One <- Bad])),
    Conductor = (conductor(1))#{
        modes => #{author => ~"smart-approve", reviewer => ~"smart-approve"}
    },
    ?assertEqual(
        [Conductor],
        shikisha_flow_store:decode(iolist_to_binary(shikisha_flow_store:encode([Conductor])))
    ),
    Clausing = (conductor(1))#{
        agents => #{author => claude, reviewer => claude},
        modes => #{author => ~"auto", reviewer => ~"auto"}
    },
    ?assertEqual(
        [Clausing],
        shikisha_flow_store:decode(iolist_to_binary(shikisha_flow_store:encode([Clausing])))
    ),
    ?assertMatch([#{modes := #{}}], Decode(maps:without([~"modes"], json_entry(conductor(1))))).

%% A mode valid when saved is refused once the driver's list shrinks, never
%% dropped to a fallback.
shrinking_modes_test() ->
    _ = application:load(shikisha),
    Decode = fun(Json) -> shikisha_flow_store:decode(file([Json])) end,
    Claude = (good(1))#{
        ~"agents" => #{~"author" => ~"claude", ~"reviewer" => ~"claude"}
    },
    Author = Claude#{~"modes" => #{~"author" => ~"default"}},
    Reviewer = Claude#{~"modes" => #{~"reviewer" => ~"default"}},
    ?assertMatch([#{modes := #{author := ~"default"}}], Decode(Author)),
    ?assertMatch([#{modes := #{reviewer := ~"default"}}], Decode(Reviewer)),
    with_shrunk_modes(fun() ->
        ?assertEqual([], Decode(Author)),
        ?assertEqual([], Decode(Reviewer))
    end).
fallback_seen_test() ->
    Decode = fun(Json) -> shikisha_flow_store:decode(file([Json])) end,
    ?assertMatch(
        [#{fallback_seen := none}], Decode(maps:remove(~"fallback_seen", good(1)))
    ),
    ?assertMatch([#{fallback_seen := <<>>}], Decode((good(1))#{~"fallback_seen" => ~""})),
    Sha = binary:copy(~"ab", 32),
    Working = (entry(7))#{
        fallback := quota,
        fallback_seen => Sha,
        agents := #{author => vibe, reviewer => vibe},
        models := #{author => ~"mistral-5-0-flash", reviewer => ~"mistral-5-0-flash"},
        sessions := #{reviewer => 4}
    },
    ?assertEqual(
        [Working],
        shikisha_flow_store:decode(iolist_to_binary(shikisha_flow_store:encode([Working])))
    ).

%% A conductor keeps what it last read, what it proposed and the flows it
%% started. A file from before conductors has none of it, and one from
%% before proposals named a repository has no repository.
conductor_test() ->
    Entry = conductor(1),
    ?assertEqual(
        [Entry], shikisha_flow_store:decode(iolist_to_binary(shikisha_flow_store:encode([Entry])))
    ),
    Task = Entry#{proposal := (maps:get(proposal, Entry))#{kind := task}},
    ?assertEqual(
        [Task], shikisha_flow_store:decode(iolist_to_binary(shikisha_flow_store:encode([Task])))
    ),
    Unnamed = Entry#{proposal := maps:without([repo], maps:get(proposal, Entry))},
    ?assertEqual(
        [Unnamed],
        shikisha_flow_store:decode(iolist_to_binary(shikisha_flow_store:encode([Unnamed])))
    ),
    Decode = fun(Json) -> shikisha_flow_store:decode(file([Json])) end,
    Json = json_entry(Entry),
    Old = maps:without([~"seen", ~"proposal", ~"children", ~"parent"], good(1)),
    ?assertMatch(
        [#{seen := none, proposal := none, children := #{}, parent := none}], Decode(Old)
    ),
    Child = Entry#{parent := 3},
    ?assertEqual(
        [Child], shikisha_flow_store:decode(iolist_to_binary(shikisha_flow_store:encode([Child])))
    ),
    #{~"proposal" := Proposal} = Json,
    Bad = [
        Json#{~"seen" => ~"not a sha"},
        Json#{~"proposal" => Proposal#{~"kind" => ~"conduct"}},
        Json#{~"proposal" => Proposal#{~"size" => ~"huge"}},
        Json#{~"proposal" => Proposal#{~"title" => ~"two\nlines\u0007"}},
        Json#{~"proposal" => Proposal#{~"title" => binary:copy(~"t", 201)}},
        Json#{~"proposal" => Proposal#{~"repo" => ~"relative/app"}},
        Json#{~"proposal" => Proposal#{~"repo" => <<"/w/a", 7>>}},
        Json#{~"children" => [#{~"id" => 7, ~"state" => ~"exploded"}]},
        Json#{~"children" => [#{~"id" => -1, ~"state" => ~"done"}]},
        Json#{~"children" => lists:duplicate(257, #{~"id" => 7, ~"state" => ~"done"})},
        Json#{~"parent" => 0},
        Json#{~"parent" => ~"3"}
    ],
    ?assertEqual([], lists:append([Decode(One) || One <- Bad])).

%% An entry with one field that is not what a flow saves is no flow; the
%% others in the file still are.
refused_test_() ->
    Bad = [
        {kind, ~"deploy"},
        {state, ~"done"},
        {reason, ~"rm -rf"},
        {fallback, ~"yes"},
        {fallback_seen, ~"yes"},
        {fallback_seen, binary:copy(~"g", 64)},
        {fallback_seen, false},
        {cwd, ~"relative/dir"},
        {task, binary:copy(~"a", 65537)},
        {round, 0},
        {rounds, 1000},
        {agents, #{~"author" => ~"gpt", ~"reviewer" => ~"vibe"}},
        {sessions, #{~"author" => -1}},
        {base, ~"--upload-pack=x"},
        {shown, ~"HEAD"},
        {branch, ~"main"},
        {files, [~"../events.jsonl"]},
        {started, -1},
        {spent, [#{~"session" => 3, ~"turns" => -2, ~"cost" => 0}]},
        {step, (step())#{~"file" => ~"/elsewhere/review-1.md"}},
        {step, (step())#{~"file" => ~"/w/.shikisha/flows/x/events.jsonl"}},
        {step, (step())#{~"role" => ~"operator"}},
        {step, (step())#{~"nudged" => ~"yes"}}
    ],
    [
        ?_assertEqual(
            [1],
            [
                Id
             || #{id := Id} <- shikisha_flow_store:decode(file([good(1), (good(2))#{Key => Value}]))
            ]
        )
     || {Key, Value} <- [{atom_to_binary(K), V} || {K, V} <- Bad]
    ].

file_test_() ->
    [
        ?_assertEqual([], shikisha_flow_store:decode(~"not json")),
        ?_assertEqual([], shikisha_flow_store:decode(~"{\"version\":2,\"flows\":[]}")),
        ?_assertEqual(
            [1], [Id || #{id := Id} <- shikisha_flow_store:decode(file([good(1), good(1)]))]
        ),
        ?_assertEqual(
            64, length(shikisha_flow_store:decode(file([good(Id) || Id <- lists:seq(1, 70)])))
        )
    ].

load_test_() ->
    {setup, fun tmp/0, fun rm/1, fun(Dir) ->
        Saved = filename:join(Dir, "s.flows"),
        ok = shikisha_flow_store:save(Saved, [entry(1)]),
        Link = filename:join(Dir, "link.flows"),
        ok = file:make_symlink(Saved, Link),
        Big = filename:join(Dir, "big.flows"),
        ok = file:write_file(Big, binary:copy(~" ", 1048577)),
        {ok, #file_info{mode = Mode}} = file:read_file_info(Saved),
        true = is_integer(Mode),
        [
            ?_assertEqual({ok, [entry(1)]}, shikisha_flow_store:load(Saved)),
            ?_assertEqual(8#600, Mode band 8#777),
            ?_assertEqual({ok, []}, shikisha_flow_store:load(filename:join(Dir, "none"))),
            ?_assertEqual({error, not_a_flows_file}, shikisha_flow_store:load(Link)),
            ?_assertEqual({error, not_a_flows_file}, shikisha_flow_store:load(Big)),
            ?_assertEqual(~"/s/sock.flows", shikisha_flow_store:beside("/s/sock"))
        ]
    end}.

%% A flow that ended is not saved, and one making its worktree not yet.
saved_test_() ->
    Data = maps:without([state], entry(1)),
    [
        ?_assertEqual(gone, shikisha_flow:saved(done, Data)),
        ?_assertEqual(gone, shikisha_flow:saved(failed, Data)),
        ?_assertEqual(gone, shikisha_flow:saved(rejected, Data)),
        ?_assertEqual(none, shikisha_flow:saved(preparing, Data)),
        ?_assertEqual(entry(1), shikisha_flow:saved(reviewing, Data#{kept => none, ended => none}))
    ].

entry(Id) ->
    #{
        id => Id,
        kind => build,
        state => reviewing,
        cwd => ~"/w",
        dir => ~"/w/.shikisha/flows/x",
        home => ~"/s/flows/x",
        task => ~"add x",
        round => 2,
        rounds => 3,
        reason => none,
        fallback => none,
        fallback_seen => none,
        agents => #{author => opencode, reviewer => vibe},
        models => #{author => <<>>, reviewer => <<>>},
        modes => #{},
        size => medium,
        sessions => #{author => 3, reviewer => 4},
        from => none,
        step => #{
            role => reviewer,
            session => 4,
            turns => 1,
            file => ~"/w/.shikisha/flows/x/review-2.md",
            nudged => false,
            prompt => ~"review\n\nWrite to: /w/.shikisha/flows/x/review-2.md"
        },
        base => ~"0123abcd",
        shown => none,
        branch => ~"flow/20261226-120000-1",
        pr => none,
        files => [~"plan.md", ~"report-1.md", ~"diff-1.md", ~"review-1.md", ~"report-2.md"],
        started => 1798000000,
        spent => #{3 => {2, 0.5, 1200}, 4 => {1, 0, 0}},
        held => none,
        seen => none,
        proposal => none,
        children => #{},
        parent => none
    }.

conductor(Id) ->
    (entry(Id))#{
        kind := conduct,
        state := at_gate,
        reason := proposed,
        agents := #{author => vibe, reviewer => vibe},
        sessions := #{author => 3},
        step := none,
        base := none,
        branch := none,
        files := [~"proposal.md"],
        seen := binary:copy(~"ab", 32),
        proposal := #{kind => build, size => small, title => ~"add x", repo => ~"/w/app"},
        children := #{7 => done, 9 => started}
    }.

waiting(Id) ->
    (entry(Id))#{
        state := waiting,
        reason := at_capacity,
        step := none,
        held := #{
            state => reviewing,
            role => reviewer,
            file => ~"/w/.shikisha/flows/x/review-1.md",
            prompt => ~"review\n\nWrite to: /w/.shikisha/flows/x/review-1.md"
        }
    }.

%% An entry as the file holds it.
good(Id) ->
    json:decode(iolist_to_binary(json:encode(json_entry(entry(Id))))).

json_entry(Entry) ->
    #{~"flows" := [Json]} = json:decode(iolist_to_binary(shikisha_flow_store:encode([Entry]))),
    Json.

step() ->
    #{~"step" := Step} = good(1),
    Step.

file(Entries) ->
    iolist_to_binary(json:encode(#{~"version" => 1, ~"flows" => Entries})).

with_shrunk_modes(Fun) ->
    {shikisha_driver, Original, Beam} = code:get_object_code(shikisha_driver),
    Dir = tmp(),
    try
        {ok, Source} = file:read_file(source()),
        Pattern = <<"modes(Name) ->\n    case agent(Name) of">>,
        Replacement =
            <<
                "modes(claude) -> [<<\"plan\">>, <<\"acceptEdits\">>, <<\"auto\">>];\n"
                "modes(Name) ->\n    case agent(Name) of"
            >>,
        Patched = binary:replace(Source, Pattern, Replacement),
        ?assertNotEqual(Source, Patched),
        Erl = binary_to_list(iolist_to_binary(filename:join(Dir, "shikisha_driver.erl"))),
        ok = file:write_file(Erl, Patched),
        {ok, shikisha_driver, Mock} = compile:file(Erl, [binary, return_errors]),
        load_driver(Mock, Erl),
        Fun()
    after
        load_driver(Original, Beam),
        rm(Dir)
    end.

source() ->
    Root = filename:dirname(filename:dirname(filename:absname(?FILE))),
    filename:join([Root, "src", "shikisha_driver.erl"]).

load_driver(Binary, File) ->
    _ = code:purge(shikisha_driver),
    {module, shikisha_driver} = code:load_binary(shikisha_driver, File, Binary),
    _ = code:purge(shikisha_driver).

tmp() ->
    Dir = filename:join(
        filename:basedir(user_cache, "shikisha-tests"),
        integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_path(Dir),
    Dir.

rm(Dir) ->
    file:del_dir_r(Dir).

%% A file from before tokens were counted reads as none taken, and a count
%% out of range as none.
tokens_test() ->
    Old = #{~"session" => 3, ~"turns" => 2, ~"cost" => 0.5},
    Spent = fun(Entry) ->
        [#{spent := Got}] = shikisha_flow_store:decode(file([(good(1))#{~"spent" => [Entry]}])),
        Got
    end,
    ?assertEqual(#{3 => {2, 0.5, 0}}, Spent(Old)),
    ?assertEqual(#{3 => {2, 0.5, 0}}, Spent(Old#{~"tokens" => -1})),
    ?assertEqual(#{3 => {2, 0.5, 900}}, Spent(Old#{~"tokens" => 900})).
