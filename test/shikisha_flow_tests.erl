-module(shikisha_flow_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

verdict_test_() ->
    [
        ?_assertEqual(accept, shikisha_flow:verdict(~"ok\n\nVERDICT: ACCEPT\n")),
        ?_assertEqual(revise, shikisha_flow:verdict(~"bad\r\nVERDICT: REVISE\r\n\r\n")),
        ?_assertEqual(accept, shikisha_flow:verdict(~"  VERDICT: ACCEPT  ")),
        ?_assertEqual(none, shikisha_flow:verdict(~"VERDICT: ACCEPT\nmore")),
        ?_assertEqual(none, shikisha_flow:verdict(~"**VERDICT: ACCEPT**")),
        ?_assertEqual(none, shikisha_flow:verdict(~"verdict: accept")),
        ?_assertEqual(none, shikisha_flow:verdict(<<>>))
    ].

roles_test_() ->
    Role = fun(Agent) -> #{agent => Agent, model => <<>>} end,
    Pair = fun(Author, Reviewer) -> {ok, #{author => Role(Author), reviewer => Role(Reviewer)}} end,
    {setup, fun() -> application:load(shikisha) end, fun(_) -> ok end, [
        ?_assertEqual(Pair(opencode, vibe), shikisha_flow:roles(#{})),
        ?_assertEqual(
            Pair(vibe, opencode), shikisha_flow:roles(#{author => vibe, reviewer => ~"opencode"})
        ),
        ?_assertEqual(Pair(claude, vibe), shikisha_flow:roles(#{author => claude})),
        ?_assertEqual({error, same_family}, shikisha_flow:roles(#{reviewer => opencode})),
        ?_assertEqual(
            Pair(opencode, opencode), shikisha_flow:roles(#{kind => task, reviewer => opencode})
        ),
        ?_assertEqual({error, invalid_size}, shikisha_flow:roles(#{kind => task, size => huge})),
        ?_assertEqual({error, invalid_agent}, shikisha_flow:roles(#{author => ~"gpt"})),
        ?_assertEqual({error, invalid_agent}, shikisha_flow:roles(#{reviewer => 42})),
        ?_assertEqual({error, invalid_size}, shikisha_flow:roles(#{kind => build, size => huge})),
        ?_assertEqual(
            Pair(opencode, vibe), shikisha_flow:roles(#{kind => build, size => ~"small"})
        ),
        ?_assertEqual(
            {error, invalid_model}, shikisha_flow:roles(#{author => ~"opencode:berget/kimi"})
        )
    ]}.

families_test() ->
    _ = application:load(shikisha),
    ok = application:set_env(shikisha, flow_families, #{opencode => ~"mistral"}),
    try
        ?assertEqual({error, same_family}, shikisha_flow:roles(#{}))
    after
        application:unset_env(shikisha, flow_families)
    end.

%% A build takes the pair the config sets for its size; the family check
%% compares models, whoever serves them.
pairs_test() ->
    _ = application:load(shikisha),
    Small = #{
        author => #{agent => opencode, model => ~"berget/deepseek-ai/DeepSeek-V4.1-Flash"},
        reviewer => #{agent => vibe, model => ~"mistral-medium-latest"}
    },
    ok = application:set_env(shikisha, flow_pairs, #{small => Small}),
    ok = application:set_env(shikisha, models, #{
        opencode => [~"berget/deepseek-ai/DeepSeek-V4.1-Flash", ~"berget/mistralai/Mistral-Small"],
        vibe => [~"mistral-medium-latest", ~"deepseek-v4-1-flash"]
    }),
    try
        ?assertEqual({ok, Small}, shikisha_flow:roles(#{kind => build, size => small})),
        ?assertMatch(
            {ok, #{author := #{agent := opencode, model := <<>>}}},
            shikisha_flow:roles(#{kind => build, size => medium})
        ),
        ?assertEqual(
            {error, same_family},
            shikisha_flow:roles(#{
                kind => build, size => small, reviewer => ~"vibe:deepseek-v4-1-flash"
            })
        ),
        ?assertEqual(
            {error, same_family},
            shikisha_flow:roles(#{author => ~"opencode:berget/mistralai/Mistral-Small"})
        )
    after
        application:unset_env(shikisha, flow_pairs),
        application:unset_env(shikisha, models)
    end.

%% A configured-invalid pair or conductor is refused, not replaced by the
%% default, and a valid configured mode stays in the role map.
configured_roles_test() ->
    _ = application:load(shikisha),
    Json = #{
        ~"flows" => #{
            ~"small" => #{
                ~"author" => ~"opencode",
                ~"reviewer" => #{~"agent" => ~"vibe", ~"mode" => ~"smart-approve"}
            },
            ~"medium" => #{
                ~"author" => ~"vibe",
                ~"reviewer" => ~"vibe"
            },
            ~"large" => #{
                ~"author" => #{~"agent" => ~"claude", ~"mode" => ~"default"},
                ~"reviewer" => #{~"agent" => ~"vibe", ~"mode" => ~"ask"}
            }
        },
        ~"conductor" => #{~"agent" => ~"vibe", ~"mode" => ~"smart-approve"}
    },
    {ok, Config, _} = shikisha_config:decode(iolist_to_binary(json:encode(Json))),
    ok = shikisha_config:take(Config),
    try
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{kind => build, size => small})
        ),
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{
                kind => build,
                size => small,
                author => ~"opencode",
                reviewer => ~"vibe"
            })
        ),
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{kind => build, size => small, author => ~"opencode"})
        ),
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{kind => build, size => small, reviewer => ~"vibe"})
        ),
        ?assertEqual(
            {error, same_family},
            shikisha_flow:roles(#{kind => build, size => medium})
        ),
        ?assertEqual(
            {ok, #{
                author => #{agent => claude, model => <<>>, mode => ~"default"},
                reviewer => #{agent => vibe, model => <<>>, mode => ~"ask"}
            }},
            shikisha_flow:roles(#{kind => build, size => large})
        ),
        ?assertEqual(
            {ok, #{
                author => #{agent => vibe, model => <<>>, mode => ~"smart-approve"},
                reviewer => #{agent => vibe, model => <<>>, mode => ~"smart-approve"}
            }},
            shikisha_flow:roles(#{kind => conduct})
        )
    after
        _ = [
            application:unset_env(shikisha, Key)
         || Key <- [
                models,
                model_families,
                flow_pairs,
                flow_invalid,
                conductor,
                sandbox,
                orders,
                notify,
                mcp_servers
            ]
        ]
    end.

%% A role override keeps the configured mode only when the actual role and
%% the new agent both accept it; the configured-role defaults are not lost.
override_modes_test() ->
    _ = application:load(shikisha),
    Json = #{
        ~"flows" => #{
            ~"small" => #{
                ~"author" => #{~"agent" => ~"vibe", ~"mode" => ~"smart-approve"},
                ~"reviewer" => #{~"agent" => ~"claude", ~"mode" => ~"default"}
            },
            ~"medium" => #{
                ~"author" => ~"opencode",
                ~"reviewer" => #{~"agent" => ~"vibe", ~"mode" => ~"ask"}
            },
            ~"large" => #{
                ~"author" => #{~"agent" => ~"claude", ~"mode" => ~"auto"},
                ~"reviewer" => #{~"agent" => ~"vibe", ~"mode" => ~"ask"}
            }
        }
    },
    {ok, Config, []} = shikisha_config:decode(iolist_to_binary(json:encode(Json))),
    ok = shikisha_config:take(Config),
    try
        ?assertEqual(
            {ok, #{
                author => #{agent => vibe, model => <<>>, mode => ~"smart-approve"},
                reviewer => #{agent => claude, model => <<>>, mode => ~"default"}
            }},
            shikisha_flow:roles(#{kind => build, size => small})
        ),
        ?assertEqual(
            {ok, #{
                author => #{agent => vibe, model => <<>>, mode => ~"smart-approve"},
                reviewer => #{agent => claude, model => <<>>, mode => ~"default"}
            }},
            shikisha_flow:roles(#{kind => build, size => small, author => ~"vibe"})
        ),
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{kind => build, size => small, author => ~"claude"})
        ),
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{kind => build, size => small, author => ~"pi"})
        ),
        ?assertEqual(
            {ok, #{
                author => #{agent => opencode, model => <<>>},
                reviewer => #{agent => pi, model => <<>>, mode => ~"ask"}
            }},
            shikisha_flow:roles(#{kind => build, size => medium, reviewer => ~"pi"})
        ),
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{kind => build, size => medium, reviewer => ~"claude"})
        ),
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{
                kind => build,
                size => medium,
                reviewer => #{~"agent" => ~"vibe", ~"mode" => ~"smart-approve"}
            })
        ),
        ?assertEqual(
            {ok, #{
                author => #{agent => vibe, model => <<>>, mode => ~"smart-approve"},
                reviewer => #{agent => claude, model => <<>>, mode => ~"default"}
            }},
            shikisha_flow:roles(#{
                kind => build,
                size => small,
                author => #{~"agent" => ~"vibe", ~"mode" => ~"smart-approve"}
            })
        ),
        ?assertEqual(
            {ok, #{
                author => #{agent => claude, model => <<>>, mode => ~"auto"},
                reviewer => #{agent => vibe, model => <<>>, mode => ~"ask"}
            }},
            shikisha_flow:roles(#{kind => build, size => large, author => ~"claude"})
        ),
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{kind => build, size => large, author => ~"pi"})
        ),
        ?assertEqual(
            {error, invalid_mode},
            shikisha_flow:roles(#{kind => build, size => large, author => ~"vibe"})
        )
    after
        _ = [
            application:unset_env(shikisha, Key)
         || Key <- [
                models,
                model_families,
                flow_pairs,
                flow_invalid,
                conductor,
                sandbox,
                orders,
                notify,
                mcp_servers
            ]
        ]
    end.

sized_test_() ->
    [
        ?_assertEqual(small, shikisha_flow:sized(~"plan\n\nSIZE: small\n")),
        ?_assertEqual(large, shikisha_flow:sized(~"SIZE: small\nmore\n  SIZE: large  \r\nend")),
        ?_assertEqual(none, shikisha_flow:sized(~"SIZE: huge")),
        ?_assertEqual(none, shikisha_flow:sized(~"size: small")),
        ?_assertEqual(none, shikisha_flow:sized(~"**SIZE: small**")),
        ?_assertEqual(none, shikisha_flow:sized(<<>>))
    ].

proposal_test_() ->
    Good = ~"\nKIND: build\nSIZE: small\nTITLE: add x\n\n## Goal\n\nx works\n",
    [
        ?_assertEqual(
            {ok, #{
                kind => build,
                size => small,
                title => ~"add x",
                repo => none,
                spec => ~"## Goal\n\nx works"
            }},
            shikisha_flow:proposal(Good)
        ),
        ?_assertMatch(
            {ok, #{repo := ~"widgrensit/app"}},
            shikisha_flow:proposal(~"KIND: build\nTITLE: t\nREPO:  widgrensit/app \n\nspec")
        ),
        ?_assertMatch({error, _}, shikisha_flow:proposal(~"KIND: build\nTITLE: t\nREPO:\n\nspec")),
        ?_assertMatch(
            {error, _}, shikisha_flow:proposal(<<"KIND: build\nTITLE: t\nREPO: a", 7, "\n\nspec">>)
        ),
        ?_assertMatch(
            {error, _},
            shikisha_flow:proposal(
                <<"KIND: build\nTITLE: t\nREPO: ", (binary:copy(~"r", 4097))/binary, "\n\nspec">>
            )
        ),
        ?_assertMatch(
            {ok, #{kind := plan, size := medium}},
            shikisha_flow:proposal(~"KIND: plan\r\nTITLE: t\r\n\r\nspec")
        ),
        ?_assertMatch(
            {ok, #{kind := task, size := small}},
            shikisha_flow:proposal(~"KIND: task\nSIZE: small\nTITLE: t\n\nspec")
        ),
        ?_assertMatch({error, _}, shikisha_flow:proposal(~"KIND: deploy\nTITLE: t\n\nspec")),
        ?_assertMatch({error, _}, shikisha_flow:proposal(~"TITLE: t\n\nspec")),
        ?_assertMatch(
            {error, _}, shikisha_flow:proposal(~"KIND: build\nSIZE: huge\nTITLE: t\n\nspec")
        ),
        ?_assertMatch({error, _}, shikisha_flow:proposal(~"KIND: build\n\nspec")),
        ?_assertMatch(
            {error, _},
            shikisha_flow:proposal(
                <<"KIND: build\nTITLE: ", (binary:copy(~"t", 201))/binary, "\n\nspec">>
            )
        ),
        ?_assertMatch({error, _}, shikisha_flow:proposal(~"KIND: build\nTITLE: t\n")),
        ?_assertMatch({error, _}, shikisha_flow:proposal(~"KIND: build\nTITLE: t\n\n  \n")),
        ?_assertMatch(
            {error, _}, shikisha_flow:proposal(<<"KIND: build\nTITLE: t", 7, "\n\nspec">>)
        ),
        ?_assertMatch({error, _}, shikisha_flow:proposal(<<>>))
    ].

%% A conductor runs both roles on the conductor of the config.
conduct_roles_test() ->
    _ = application:load(shikisha),
    Role = #{agent => vibe, model => ~"mistral-medium-latest"},
    ok = application:set_env(shikisha, conductor, Role),
    ok = application:set_env(shikisha, models, #{vibe => [~"mistral-medium-latest"]}),
    try
        ?assertEqual(
            {ok, #{author => Role, reviewer => Role}}, shikisha_flow:roles(#{kind => conduct})
        )
    after
        application:unset_env(shikisha, conductor),
        application:unset_env(shikisha, models)
    end.

mode_test_() ->
    [
        ?_assertEqual(~"ask", shikisha_flow:mode(vibe)),
        ?_assertEqual(~"default", shikisha_flow:mode(claude)),
        ?_assertEqual(none, shikisha_flow:mode(opencode))
    ].

%% A resumed waiting flow opens the role's session with the resolved mode,
%% and unset keeps the old default; a tampered mode fails before any spawn.
open_modes_test() ->
    _ = application:load(shikisha),
    with_fleet(fun() ->
        Held = fun(Role, File) ->
            #{
                state => reviewing,
                role => Role,
                file => File,
                prompt => ~"prompt"
            }
        end,
        Cases = [
            {build, reviewer, #{author => opencode, reviewer => vibe},
                #{author => <<>>, reviewer => <<>>}, #{reviewer => ~"ask"}, ~"ask"},
            {build, reviewer, #{author => opencode, reviewer => vibe},
                #{author => <<>>, reviewer => <<>>}, #{}, ~"ask"},
            {build, reviewer, #{author => opencode, reviewer => claude},
                #{author => <<>>, reviewer => <<>>}, #{}, ~"default"},
            {build, author, #{author => vibe, reviewer => claude},
                #{author => <<>>, reviewer => <<>>}, #{author => ~"smart-approve"},
                ~"smart-approve"},
            {build, author, #{author => claude, reviewer => vibe},
                #{author => <<>>, reviewer => <<>>}, #{author => ~"auto"}, ~"auto"}
        ],
        lists:foreach(
            fun({Kind, Role, Agents, Models, Modes, Mode}) ->
                Entry = resume_entry(Kind, Role, Agents, Models, Modes, Held(Role, file(Role))),
                Data = resume_data(Entry),
                {next_state, Next, _Opened, _Actions} = shikisha_flow:handle_event(
                    {timeout, slot}, slot, waiting, Data
                ),
                ?assertNotEqual(failed, Next),
                Started =
                    receive
                        {fleet_start, Opts} -> Opts
                    after 1000 -> error(no_start)
                    end,
                ?assertEqual(Mode, maps:get(mode, Started))
            end,
            Cases
        ),
        %% An author with no configured mode gets no mode key at all.
        Entry = resume_entry(
            build,
            author,
            #{author => opencode, reviewer => vibe},
            #{author => <<>>, reviewer => <<>>},
            #{},
            Held(author, file(author))
        ),
        Data = resume_data(Entry),
        {next_state, Next, _Opened, _Actions} = shikisha_flow:handle_event(
            {timeout, slot}, slot, waiting, Data
        ),
        ?assertNotEqual(failed, Next),
        Started =
            receive
                {fleet_start, Opts} -> Opts
            after 1000 -> error(no_start)
            end,
        ?assertNot(maps:is_key(mode, Started))
    end).

open_refusals_test() ->
    _ = application:load(shikisha),
    with_fleet(fun() ->
        Held = #{
            state => reviewing,
            role => reviewer,
            file => ~"/w/.shikisha/flows/x/review-1.md",
            prompt => ~"prompt"
        },
        Bad = [
            {build, reviewer, #{author => opencode, reviewer => vibe},
                #{author => <<>>, reviewer => <<>>}, #{reviewer => ~"smart-approve"}},
            {build, reviewer, #{author => opencode, reviewer => claude},
                #{author => <<>>, reviewer => <<>>}, #{reviewer => ~"auto"}},
            {build, author, #{author => claude, reviewer => vibe},
                #{author => <<>>, reviewer => <<>>}, #{author => ~"plan"}},
            {conduct, author, #{author => claude, reviewer => claude},
                #{author => <<>>, reviewer => <<>>}, #{author => ~"auto", reviewer => ~"plan"}},
            {conduct, author, #{author => claude, reviewer => claude},
                #{author => <<>>, reviewer => <<>>}, #{author => ~"plan"}},
            {build, reviewer, #{author => opencode, reviewer => vibe},
                #{author => <<>>, reviewer => <<>>}, #{reviewer => 7}},
            {build, reviewer, #{author => opencode, reviewer => vibe},
                #{author => <<>>, reviewer => <<>>}, #{bogus => ~"ask"}}
        ],
        lists:foreach(
            fun({Kind, Role, Agents, Models, Modes}) ->
                Entry = resume_entry(Kind, Role, Agents, Models, Modes, Held),
                Data = resume_data(Entry),
                {next_state, failed, Failed} = shikisha_flow:handle_event(
                    {timeout, slot}, slot, waiting, Data
                ),
                ?assertEqual(invalid_mode, maps:get(reason, Failed)),
                receive
                    {fleet_start, _Opts} -> error(session_started)
                after 50 -> ok
                end
            end,
            Bad
        )
    end).

%% A task never opens its reviewer, so a stale reviewer mode does not block
%% the author, while an invalid opened-role mode still refuses before spawn.
task_open_test() ->
    _ = application:load(shikisha),
    with_fleet(fun() ->
        Held = #{
            state => briefing,
            role => author,
            file => ~"/w/.shikisha/flows/x/report-1.md",
            prompt => ~"prompt"
        },
        Good = resume_entry(
            task,
            author,
            #{author => claude, reviewer => vibe},
            #{author => <<>>, reviewer => <<>>},
            #{author => ~"auto", reviewer => ~"smart-approve"},
            Held
        ),
        Data = resume_data(Good),
        {next_state, Next, _Opened, _Actions} = shikisha_flow:handle_event(
            {timeout, slot}, slot, waiting, Data
        ),
        ?assertNotEqual(failed, Next),
        Started =
            receive
                {fleet_start, Opts} -> Opts
            after 1000 -> error(no_start)
            end,
        ?assertEqual(~"auto", maps:get(mode, Started)),
        Bad = resume_entry(
            task,
            author,
            #{author => claude, reviewer => vibe},
            #{author => <<>>, reviewer => <<>>},
            #{author => ~"plan", reviewer => ~"ask"},
            Held
        ),
        BadData = resume_data(Bad),
        {next_state, failed, Failed} = shikisha_flow:handle_event(
            {timeout, slot}, slot, waiting, BadData
        ),
        ?assertEqual(invalid_mode, maps:get(reason, Failed)),
        receive
            {fleet_start, _Opts} -> error(session_started)
        after 50 -> ok
        end
    end).

%% Conduct uses the conductor rule in either slot and passes the conductor id.
conduct_open_test() ->
    _ = application:load(shikisha),
    with_fleet(fun() ->
        Held = #{
            state => authoring,
            role => author,
            file => ~"/w/.shikisha/flows/x/proposal.md",
            prompt => ~"prompt"
        },
        lists:foreach(
            fun({Agent, Mode}) ->
                Entry = resume_entry(
                    conduct,
                    author,
                    #{author => Agent, reviewer => Agent},
                    #{author => <<>>, reviewer => <<>>},
                    #{author => Mode, reviewer => Mode},
                    Held
                ),
                Data = resume_data(Entry),
                {next_state, Next, _Opened, _Actions} = shikisha_flow:handle_event(
                    {timeout, slot}, slot, waiting, Data
                ),
                ?assertNotEqual(failed, Next),
                Started =
                    receive
                        {fleet_start, Opts} -> Opts
                    after 1000 -> error(no_start)
                    end,
                ?assertEqual(Mode, maps:get(mode, Started)),
                ?assertEqual(maps:get(id, Data), maps:get(conductor, Started))
            end,
            [{claude, ~"auto"}, {vibe, ~"smart-approve"}]
        )
    end).

with_fleet(Fun) ->
    Parent = self(),
    Pg =
        case whereis(shikisha) of
            undefined ->
                {ok, P} = pg:start_link(shikisha),
                {started, P};
            Existing ->
                {existing, Existing}
        end,
    Pid = spawn_link(fun() -> fleet_loop(Parent, 1) end),
    try
        undefined = whereis(shikisha_fleet),
        true = register(shikisha_fleet, Pid),
        Fun()
    after
        case whereis(shikisha_fleet) of
            Pid ->
                try
                    unregister(shikisha_fleet)
                catch
                    error:_ -> ok
                end;
            _ ->
                ok
        end,
        Pid ! stop,
        receive
            {'EXIT', Pid, _} -> ok
        after 0 -> ok
        end,
        case Pg of
            {started, Scope} -> gen_server:stop(Scope);
            {existing, _} -> ok
        end
    end.

fleet_loop(Parent, Next) ->
    receive
        {'$gen_call', From, {start, Opts}} ->
            Parent ! {fleet_start, Opts},
            gen_server:reply(From, {ok, Next}),
            fleet_loop(Parent, Next + 1);
        {'$gen_call', From, Request} ->
            Parent ! {fleet_other, Request},
            gen_server:reply(From, {ok, 1}),
            fleet_loop(Parent, Next);
        stop ->
            ok
    end.

file(Role) ->
    <<(atom_to_binary(Role))/binary, "-1.md">>.

resume_data(Entry) ->
    {ok, waiting, Data, _Actions} = shikisha_flow:init({maps:get(id, Entry), #{resume => Entry}}),
    Data.

resume_entry(Kind, Role, Agents, Models, Modes, Held) ->
    #{
        id => 1,
        kind => Kind,
        state => waiting,
        cwd => ~"/w",
        dir => <<>>,
        task => ~"task",
        round => 1,
        rounds => 3,
        reason => none,
        agents => Agents,
        models => Models,
        modes => Modes,
        size => medium,
        sessions => #{},
        from => none,
        step => none,
        base => none,
        shown => none,
        branch => none,
        pr => none,
        files => [],
        started => 1798000000,
        spent => #{},
        held => Held#{role => Role},
        seen => none,
        proposal => none,
        children => #{},
        parent => none
    }.

%% Every prompt names the file to write on its last line.
prompt_test_() ->
    Prompts = [
        {author, ~"task", ~"/d/plan-1.md"},
        {reviewer, ~"task", ~"/d/plan-1.md", ~"/d/review-1.md"},
        {revise, ~"/d/review-1.md", ~"/d/plan-2.md"},
        {back, ~"note", ~"/d/plan-2.md"},
        {build, ~"flow/x", ~"task", ~"/d/report-1.md"},
        {task, ~"flow/x", ~"task", ~"/d/report-1.md"},
        {build_reviewer, ~"task", ~"/d/report-1.md", ~"/d/diff-1.md", ~"/d/review-1.md",
            ~"0123456789abcdef"},
        {fix, ~"/d/review-1.md", ~"/d/report-2.md"},
        {back_build, ~"note", ~"/d/report-2.md"},
        {land_fix, ~"https://github.com/o/r/pull/1", ~"flow/x", ~"fix", none, ~"/d/report-2.md"},
        {land_fix, ~"https://github.com/o/r/pull/1", ~"flow/x", ~"fix", ~"/d/c.md",
            ~"/d/report-2.md"},
        {missing, ~"/d/plan-1.md"},
        {no_verdict, ~"/d/review-1.md"}
    ],
    [
        ?_assertMatch(
            [_, <<"/d/", _/binary>>], binary:split(shikisha_flow:prompt(P), ~"Write to: ")
        )
     || P <- Prompts
    ].

%% A build's reviewer is told the nonce its severity line must carry.
nonce_test() ->
    Prompt = shikisha_flow:prompt(
        {build_reviewer, ~"task", ~"/d/report-1.md", ~"/d/diff-1.md", ~"/d/review-1.md",
            ~"0123456789abcdef"}
    ),
    ?assertNotEqual(nomatch, binary:match(Prompt, ~"exactly HIGHEST 0123456789abcdef: ")).

%% Reviewers are steered off the shell, whose reads stop to ask.
reading_test_() ->
    [
        ?_assertNotEqual(nomatch, binary:match(shikisha_flow:prompt(P), ~"not the shell"))
     || P <- [
            {reviewer, ~"task", ~"/d/plan-1.md", ~"/d/review-1.md"},
            {build_reviewer, ~"task", ~"/d/report-1.md", ~"/d/diff-1.md", ~"/d/review-1.md",
                ~"0123456789abcdef"}
        ]
    ].

read_test_() ->
    {setup, fun tmp/0, fun rm/1, fun(Dir) ->
        File = filename:join(Dir, "a.md"),
        ok = file:write_file(File, ~"text"),
        Link = filename:join(Dir, "link.md"),
        ok = file:make_symlink(File, Link),
        Big = filename:join(Dir, "big.md"),
        ok = file:write_file(Big, binary:copy(~"x", 1048577)),
        Bad = filename:join(Dir, "bad.md"),
        ok = file:write_file(Bad, <<255, 254>>),
        Empty = filename:join(Dir, "empty.md"),
        ok = file:write_file(Empty, <<>>),
        Exact = filename:join(Dir, "exact.md"),
        ok = file:write_file(Exact, binary:copy(~"x", 1048576)),
        [
            ?_assertEqual({ok, <<>>}, shikisha_flow_file:read(bin(Empty))),
            ?_assertMatch({ok, <<_:1048576/binary>>}, shikisha_flow_file:read(bin(Exact))),
            ?_assertEqual({ok, ~"text"}, shikisha_flow_file:read(bin(File))),
            ?_assertEqual({error, not_regular}, shikisha_flow_file:read(bin(Link))),
            ?_assertEqual({error, not_regular}, shikisha_flow_file:read(bin(Dir))),
            ?_assertEqual({error, too_big}, shikisha_flow_file:read(bin(Big))),
            ?_assertEqual({error, not_text}, shikisha_flow_file:read(bin(Bad))),
            ?_assertEqual(
                {error, missing}, shikisha_flow_file:read(bin(filename:join(Dir, "none")))
            )
        ]
    end}.

%% A flow's own directory is under the data directory, private, named as
%% its directory in the worktree is, and reached by a path with no link.
home_test_() ->
    {setup,
        fun() ->
            Dir = tmp(),
            Real = filename:join(Dir, "real"),
            ok = file:make_dir(Real),
            ok = file:make_symlink(Real, filename:join(Dir, "state")),
            ok = application:set_env(shikisha, data_dir, bin(filename:join(Dir, "state"))),
            Dir
        end,
        fun(Dir) ->
            application:unset_env(shikisha, data_dir),
            rm(Dir)
        end,
        fun(Dir) ->
            {ok, Home} = shikisha_flow_file:home(~"/w/.shikisha/flows/20261230-120000-7"),
            {ok, #file_info{mode = Mode}} = file:read_file_info(Home),
            true = is_integer(Mode),
            Kept = shikisha_flow_file:keep(Home, ~"plan-1.md", ~"a plan"),
            {ok, Real} = shikisha_sandbox:real(Dir),
            [
                ?_assertEqual(
                    bin(filename:join([Real, "real", "flows", "20261230-120000-7"])), Home
                ),
                ?_assertEqual(8#700, Mode band 8#777),
                ?_assertEqual(ok, Kept),
                ?_assertEqual(
                    {ok, ~"a plan"},
                    shikisha_flow_file:read(shikisha_flow_file:path(Home, ~"plan-1.md"))
                ),
                ?_assertEqual({ok, Home}, shikisha_flow_file:home(~"/v/20261230-120000-7"))
            ]
        end}.

%% A flow's directory in a worktree an agent writes is made part by part and
%% never through a link, and a file is read only from a directory whose path
%% has no link in it.
planted_test_() ->
    {setup, fun tmp/0, fun rm/1, fun(Dir) ->
        {ok, Chars} = shikisha_sandbox:real(Dir),
        Real = bin(Chars),
        At = fun(Name) -> shikisha_flow_file:path(Real, Name) end,
        Tree = At(~"tree"),
        Out = At(~"out"),
        Clean = At(~"clean"),
        Linked = At(~"linked"),
        ok = filelib:ensure_path(shikisha_flow_file:path(Out, ~"flows")),
        ok = file:make_dir(Tree),
        ok = file:make_symlink(Out, shikisha_flow_file:path(Tree, ~".shikisha")),
        Planted = shikisha_flow_file:dir(Tree, 7),
        ok = file:make_dir(Clean),
        {ok, Made} = shikisha_flow_file:dir(Clean, 7),
        ok = file:write_file(shikisha_flow_file:path(Made, ~"report-1.md"), ~"mine"),
        ok = file:write_file(shikisha_flow_file:path(Out, ~"report-1.md"), ~"secret"),
        ok = file:make_symlink(Out, Linked),
        [
            ?_assertEqual({error, not_a_directory}, Planted),
            ?_assertEqual({ok, []}, file:list_dir(shikisha_flow_file:path(Out, ~"flows"))),
            ?_assertEqual(Clean, filename:dirname(filename:dirname(filename:dirname(Made)))),
            ?_assertEqual(
                {ok, ~"mine"},
                shikisha_flow_file:written(shikisha_flow_file:path(Made, ~"report-1.md"))
            ),
            ?_assertEqual(
                {error, not_regular},
                shikisha_flow_file:written(shikisha_flow_file:path(Linked, ~"report-1.md"))
            ),
            %% Notes and rules beside a config reached through a link are read.
            ?_assertEqual(
                {ok, ~"secret"},
                shikisha_flow_file:read(shikisha_flow_file:path(Linked, ~"report-1.md"))
            )
        ]
    end}.

%% A flow from before flows had a directory of their own, or with one that is
%% not under the data directory, gets one and trusts nothing it showed.
homed_test_() ->
    {setup,
        fun() ->
            Dir = tmp(),
            ok = application:set_env(shikisha, data_dir, bin(filename:join(Dir, "state"))),
            Dir
        end,
        fun(Dir) ->
            application:unset_env(shikisha, data_dir),
            rm(Dir)
        end,
        fun(_Dir) ->
            Old = #{
                id => 3,
                dir => ~"/w/.shikisha/flows/20261230-120000-3",
                files => [~"diff-1.md"],
                shown => ~"0123abcd",
                spent => #{}
            },
            {ok, at_gate, New} = shikisha_flow:code_change(old, at_gate, Old, none),
            {ok, at_gate, Again} = shikisha_flow:code_change(old, at_gate, New, none),
            {ok, at_gate, Moved} = shikisha_flow:code_change(
                old, at_gate, New#{home := ~"/w/.shikisha/flows/20261230-120000-3"}, none
            ),
            [
                ?_assertMatch(#{files := [], shown := none}, New),
                ?_assert(shikisha_flow_file:owned(maps:get(home, New))),
                ?_assertEqual(New, Again),
                ?_assertEqual(maps:get(home, New), maps:get(home, Moved)),
                ?_assertNot(shikisha_flow_file:owned(~"/w/.shikisha/flows/x")),
                ?_assertNot(shikisha_flow_file:owned(shikisha_flow_file:root()))
            ]
        end}.

%% A worktree's `.git` is a file naming its git directory, whose `commondir`
%% names the repository's own; the exclude file is there.
exclude_test_() ->
    {setup, fun tmp/0, fun rm/1, fun(Dir) ->
        Main = filename:join(Dir, "main"),
        Tree = filename:join(Dir, "tree"),
        GitDir = filename:join([Main, ".git", "worktrees", "tree"]),
        ok = filelib:ensure_path(GitDir),
        ok = filelib:ensure_path(filename:join(Tree, "sub")),
        ok = file:write_file(filename:join(Tree, ".git"), ["gitdir: ", GitDir, "\n"]),
        ok = file:write_file(filename:join(GitDir, "commondir"), "../..\n"),
        Exclude = filename:join([Main, ".git", "info", "exclude"]),
        Bare = filename:join(Dir, "bare"),
        ok = filelib:ensure_path(Bare),
        fun() ->
            ?assertEqual(ok, shikisha_flow_file:exclude(bin(filename:join(Tree, "sub")))),
            ?assertEqual({ok, ~".shikisha/\n"}, file:read_file(Exclude)),
            ?assertEqual(ok, shikisha_flow_file:exclude(bin(Tree))),
            ?assertEqual({ok, ~".shikisha/\n"}, file:read_file(Exclude)),
            ok = file:write_file(Exclude, ~"*.log"),
            ?assertEqual(ok, shikisha_flow_file:exclude(bin(Main))),
            ?assertEqual({ok, ~"*.log\n.shikisha/\n"}, file:read_file(Exclude))
        end
    end}.

dir_test() ->
    Dir = tmp(),
    try
        {ok, One} = shikisha_flow_file:dir(bin(Dir), 7),
        ?assert(filelib:is_dir(One)),
        ?assertMatch(<<_:15/binary, "-7">>, filename:basename(One)),
        ok = shikisha_flow_file:event(One, #{event => started}),
        {ok, Line} = file:read_file(filename:join(One, "events.jsonl")),
        ?assertMatch(#{~"event" := ~"started", ~"at" := At} when is_integer(At), json:decode(Line))
    after
        rm(Dir)
    end.

manual_outward_test_() ->
    Events = [
        {shipping, {timeout, poll}, poll},
        {pushing, internal, push},
        {pushing, info, {pushed, ok}},
        {landing, internal, land},
        {landing, info, {landed, {error, stopped}}},
        {merging, info, {merged, ok}}
    ],
    Manual = [{quota, none}, {none, quota_exhausted}, {none, stale_report}, {none, manual_review}],
    [
        ?_assertMatch(
            {next_state, at_gate, #{reason := manual_review, sessions := #{}, step := none}, _},
            manual_outward(State, Type, Content, Fallback, Reason)
        )
     || {State, Type, Content} <- Events, {Fallback, Reason} <- Manual
    ].

manual_outward(State, Type, Content, Fallback, Reason) ->
    Base = manual_event_data(Fallback, Reason),
    Expected = Base#{reason => manual_review},
    Data = Base#{kept => shikisha_flow:saved(at_gate, Expected)},
    shikisha_flow:handle_event(Type, Content, State, Data).

manual_gate_event_test() ->
    Data = manual_event_data(none, quota_exhausted),
    From = {self(), make_ref()},
    ?assertEqual(
        keep_state_and_data,
        shikisha_flow:handle_event(internal, {order, approve, ~"nightly"}, at_gate, Data)
    ),
    ?assertEqual(
        keep_state_and_data,
        shikisha_flow:handle_event({timeout, order}, {merge, ~"nightly"}, at_gate, Data)
    ),
    ?assertMatch(
        {keep_state_and_data, [{reply, From, {error, manual_review}}]},
        shikisha_flow:handle_event({call, From}, {decide, approve}, at_gate, Data)
    ).

marked_working_event_test() ->
    Marked = manual_event_data(quota, none),
    ?assertEqual(
        keep_state_and_data,
        shikisha_flow:handle_event(info, unrelated, authoring, Marked)
    ),
    ReasonOnly = manual_event_data(none, quota_exhausted),
    Expected = ReasonOnly#{reason => manual_review},
    Data = ReasonOnly#{kept => shikisha_flow:saved(at_gate, Expected)},
    ?assertMatch(
        {next_state, at_gate, #{reason := manual_review}, _},
        shikisha_flow:handle_event(info, unrelated, authoring, Data)
    ),
    ?assertEqual(
        keep_state_and_data,
        shikisha_flow:handle_event(info, unrelated, done, manual_event_data(none, manual_review))
    ).

marked_terminal_event_test_() ->
    Data = (manual_event_data(quota, rejected))#{
        kind => conduct,
        sessions => #{author => 11}
    },
    [
        ?_assertEqual(
            keep_state_and_data,
            shikisha_flow:handle_event(info, {shikisha, 11, gone}, State, Data)
        )
     || State <- [done, rejected, failed]
    ].

manual_event_data(Fallback, Reason) ->
    #{
        id => 7,
        home => <<>>,
        sessions => #{},
        step => none,
        held => none,
        order => held,
        reason => Reason,
        fallback => Fallback,
        files => [],
        kept => none
    }.

restore_fallback_test_() ->
    Working = restore_fallback(),
    Closed = (restore_fallback())#{
        reason => quota_exhausted,
        fallback_seen => none,
        sessions => #{},
        step => none
    },
    [
        ?_assertMatch(
            {ok, authoring, _},
            shikisha_flow:code_change(old, authoring, Working, none)
        ),
        ?_assertMatch(
            {ok, reviewing, _},
            shikisha_flow:code_change(
                old,
                reviewing,
                Working#{
                    sessions => #{author => 11, reviewer => 12},
                    step => #{role => reviewer, session => 12}
                },
                none
            )
        ),
        ?_assertMatch(
            {ok, at_gate, _},
            shikisha_flow:code_change(old, at_gate, Closed, none)
        ),
        ?_assertMatch(
            {ok, at_gate, #{reason := manual_review, sessions := #{}, step := none}},
            shikisha_flow:code_change(
                old,
                at_gate,
                Closed#{
                    models := #{author => ~"mistral-5-0-nano", reviewer => ~"mistral-5-0-flash"}
                },
                none
            )
        ),
        ?_assertMatch(
            {ok, at_gate, #{reason := manual_review, order := held}},
            shikisha_flow:code_change(old, pushing, Closed, none)
        ),
        ?_assertMatch(
            {ok, at_gate, #{reason := manual_review}},
            shikisha_flow:code_change(
                old, authoring, Working#{fallback_seen := none, sessions := #{}, step := none}, none
            )
        ),
        ?_assertMatch(
            {ok, at_gate, #{reason := manual_review, fallback := none}},
            shikisha_flow:code_change(
                old,
                authoring,
                (restore_fallback())#{
                    fallback => none,
                    reason => quota_exhausted,
                    sessions => #{},
                    step => none
                },
                none
            )
        )
    ].

restore_fallback() ->
    #{
        id => 7,
        home => <<>>,
        dir => <<>>,
        kept => none,
        reason => none,
        fallback => quota,
        fallback_seen => binary:copy(~"a", 64),
        agents => #{author => vibe, reviewer => vibe},
        models => #{author => ~"mistral-5-0-flash", reviewer => ~"mistral-5-0-flash"},
        sessions => #{author => 11},
        step => #{role => author, session => 11},
        held => none,
        order => held,
        spent => #{}
    }.

tmp() ->
    Dir = filename:join(
        filename:basedir(user_cache, "shikisha-tests"),
        integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_path(Dir),
    Dir.

rm(Dir) ->
    file:del_dir_r(Dir).

bin(Path) ->
    unicode:characters_to_binary(Path).

%% A conductor hears where an approved plan is, to propose its builds, and
%% why a flow failed; the proposal comes back to the gate only while it
%% talks.
child_test() ->
    Plan = #{
        id => 9,
        kind => plan,
        state => done,
        turns => 6,
        cost => 0.13,
        dir => ~"/w/app-plan-1/.shikisha/flows/x",
        home => ~"/s/flows/x",
        files => [~"plan-1.md", ~"review-1.md", ~"plan-2.md", ~"review-2.md"]
    },
    Told = shikisha_flow:prompt({child, Plan, false}),
    ?assertNotEqual(nomatch, binary:match(Told, ~"Its plan is /s/flows/x/plan-2.md.")),
    ?assertNotEqual(nomatch, binary:match(Told, ~"Propose the builds")),
    Failed = #{id => 10, kind => build, state => failed, reason => not_a_repo},
    Talking = shikisha_flow:prompt({child, Failed, true}),
    ?assertNotEqual(nomatch, binary:match(Talking, ~"its directory is not in a git repository")),
    ?assertNotEqual(nomatch, binary:match(Talking, ~"goes back to the operator's gate")),
    ?assertEqual(
        nomatch, binary:match(shikisha_flow:prompt({child, Failed, false}), ~"goes back")
    ).

%% A flow works in one repository: the author of a build writes only in its
%% worktree, a plan names other repositories as follow-ups, and a conductor
%% proposes one flow per repository.
one_repository_test() ->
    Build = shikisha_flow:prompt({build, ~"flow/x", ~"task", ~"/w/r.md"}),
    ?assertNotEqual(nomatch, binary:match(Build, ~"make no other worktree, branch or clone")),
    Plan = shikisha_flow:prompt({author, ~"task", ~"/w/p.md"}),
    ?assertNotEqual(nomatch, binary:match(Plan, ~"Follow-ups")),
    Conduct = shikisha_flow:prompt({conduct, ~"task", ~"/w/proposal.md", none, ~"RULES-HERE\n\n"}),
    ?assertNotEqual(nomatch, binary:match(Conduct, ~"A proposal is for one repository")),
    ?assertNotEqual(nomatch, binary:match(Conduct, ~"RULES-HERE")),
    ?assertNotEqual(nomatch, binary:match(Conduct, ~"KIND: task")).

%% The author of a task is told nobody but the operator reviews it.
task_prompt_test() ->
    Task = shikisha_flow:prompt({task, ~"flow/x", ~"do y", ~"/w/r.md"}),
    ?assertNotEqual(nomatch, binary:match(Task, ~"shikisha task flow")),
    ?assertNotEqual(nomatch, binary:match(Task, ~"there is no reviewer")),
    ?assertNotEqual(nomatch, binary:match(Task, ~"make no other worktree, branch or clone")),
    Build = shikisha_flow:prompt({build, ~"flow/x", ~"do y", ~"/w/r.md"}),
    ?assertEqual(nomatch, binary:match(Build, ~"there is no reviewer")).
