-module(shikisha_orders_tests).

-include_lib("eunit/include/eunit.hrl").

%% 2027-01-01T00:00:00Z
-define(NOW, 1798761600).
-define(DAY, 86400).

-spec order() -> #{binary() => json:decode_value()}.
order() ->
    #{
        ~"name" => ~"own-tools",
        ~"repos" => [~"/w/shikisha/", ~"/w/kanpan"],
        ~"kinds" => [~"build"],
        ~"until" => ~"2027-01-07",
        ~"protect" => [~"src/shikisha_conn.erl", ~"priv/"]
    }.

decode_test() ->
    ?assertEqual({[], []}, shikisha_orders:decode(null, ?NOW)),
    {[Order], []} = shikisha_orders:decode([order()], ?NOW),
    ?assertEqual(
        #{
            name => ~"own-tools",
            repos => [~"/w/shikisha", ~"/w/kanpan"],
            kinds => [build],
            sizes => [small],
            until => ?NOW + 7 * ?DAY,
            protect => [~"src/shikisha_conn.erl", ~"priv/"],
            acts => [merge, ship],
            veto => 15 * 60000,
            only => []
        },
        Order
    ),
    {[Tiered], []} = shikisha_orders:decode(
        [
            (order())#{
                ~"acts" => [~"ship"], ~"veto_minutes" => 5, ~"only" => [~"docs/", ~"README.md"]
            }
        ],
        ?NOW
    ),
    ?assertMatch(#{acts := [ship], veto := 300000, only := [~"docs/", ~"README.md"]}, Tiered),
    {[Sized], []} = shikisha_orders:decode(
        [(order())#{~"sizes" => [~"medium", ~"small"]}], ?NOW
    ),
    ?assertEqual([medium, small], maps:get(sizes, Sized)).

%% An order of tasks covers a conductor's task, which starts as a build, and
%% not the builds the operator starts.
task_test() ->
    {[Order], []} = shikisha_orders:decode([(order())#{~"kinds" => [~"task"]}], ?NOW),
    ?assertEqual([task], maps:get(kinds, Order)),
    Flow = #{kind => task, size => small, repo => ~"/w/shikisha"},
    ?assertEqual([Order], shikisha_orders:covers([Order], Flow, ?NOW)),
    ?assertEqual([], shikisha_orders:covers([Order], Flow#{kind := build}, ?NOW)).

%% An order with any field wrong is left out and named; the others stay.
skipped_test_() ->
    Bad = fun(Change) -> maps:merge(order(), Change) end,
    [
        ?_assertEqual(
            {[], [~"orders: own-tools"]}, shikisha_orders:decode([Bad(Change)], ?NOW)
        )
     || Change <- [
            #{~"until" => ~"2026-12-31"},
            #{~"until" => ~"2027-02-02"},
            #{~"until" => ~"2027-02-30"},
            #{~"until" => ~"next week"},
            #{~"until" => 20270107},
            #{~"repos" => []},
            #{~"repos" => [~"w/shikisha"]},
            #{~"repos" => [~"/w/../etc"]},
            #{~"repos" => [~"/w", 3]},
            #{~"kinds" => [~"plan"]},
            #{~"kinds" => []},
            #{~"kinds" => ~"build"},
            #{~"sizes" => [~"huge"]},
            #{~"sizes" => []},
            #{~"sizes" => ~"small"},
            #{~"acts" => [~"merge"]},
            #{~"acts" => [~"ship", ~"deploy"]},
            #{~"acts" => []},
            #{~"veto_minutes" => 0},
            #{~"veto_minutes" => 1441},
            #{~"veto_minutes" => ~"15"},
            #{~"only" => [~"/docs"]},
            #{~"only" => [~"docs/*.md"]},
            #{~"only" => ~"docs/"},
            #{~"protect" => [~"./src/x.erl"]},
            #{~"protect" => [~"src//x.erl"]},
            #{~"protect" => [~"*.sh"]},
            #{~"protect" => [~"src/[ab].erl"]},
            #{~"protect" => [~"src/./x"]},
            #{~"protect" => [~"/etc/passwd"]},
            #{~"protect" => [~"../x"]},
            #{~"protect" => [~""]},
            #{~"protect" => ~"src/"}
        ]
    ] ++
        [
            ?_assertEqual({[], [~"orders"]}, shikisha_orders:decode([Bad(Change)], ?NOW))
         || Change <- [#{~"name" => ~"Own Tools"}, #{~"name" => 7}]
        ] ++
        [
            ?_assertEqual({[], [~"orders"]}, shikisha_orders:decode(#{}, ?NOW)),
            ?_assertEqual(
                {[], [~"orders"]},
                shikisha_orders:decode([order() || _ <- lists:seq(1, 17)], ?NOW)
            ),
            ?_assertMatch(
                {[#{name := ~"own-tools"}], [~"orders"]},
                shikisha_orders:decode([order(), 3], ?NOW)
            )
        ].

%% An order covers a build of its repositories, kinds and sizes until the end
%% of its last day, and nothing else.
covers_test() ->
    {[Order], []} = shikisha_orders:decode([order()], ?NOW),
    Build = #{kind => build, size => small, repo => ~"/w/shikisha"},
    ?assertEqual([Order], shikisha_orders:covers([Order], Build, ?NOW)),
    ?assertEqual(
        [Order], shikisha_orders:covers([Order], Build#{repo := ~"/w/kanpan/"}, ?NOW)
    ),
    ?assertEqual([Order], shikisha_orders:covers([Order], Build, ?NOW + 7 * ?DAY - 1)),
    [
        ?assertEqual([], shikisha_orders:covers(Orders, Flow, Now))
     || {Orders, Flow, Now} <- [
            {[], Build, ?NOW},
            {[Order], Build, ?NOW + 7 * ?DAY},
            {[Order], Build#{kind := task}, ?NOW},
            {[Order], Build#{repo := ~"/w/shikisha/sub"}, ?NOW},
            {[Order], Build#{kind := plan}, ?NOW},
            {[Order], Build#{size := medium}, ?NOW},
            {[Order], Build#{repo := ~"/w/shikisha-flow-3"}, ?NOW},
            {[Order], Build#{repo := ~"/w"}, ?NOW}
        ]
    ].

%% What an order protects, and what is protected whatever it says.
protected_test_() ->
    {[Order], []} = shikisha_orders:decode([order()], ?NOW),
    [
        ?_assertEqual(none, shikisha_orders:protected([], Order)),
        ?_assertEqual(
            none,
            shikisha_orders:protected(
                [
                    ~"src/shikisha_flow.erl",
                    ~"test/shikisha_conn_tests.erl",
                    ~"docs/flows.md",
                    ~"docs/adrx",
                    ~"privacy.md",
                    ~"rebar.config.script.md",
                    ~"src/claude.erl",
                    ~"docs/adr.md"
                ],
                Order
            )
        )
    ] ++
        [
            ?_assertEqual({ok, Path}, shikisha_orders:protected([~"src/a.erl", Path], Order))
         || Path <- [
                ~"src/shikisha_conn.erl",
                ~"SRC/Shikisha_Conn.erl",
                ~"priv/static/app.js",
                ~"priv",
                ~".github/workflows/ci.yml",
                ~".github",
                ~".claude/settings.json",
                ~"apps/x/.pi/extensions/a.ts",
                ~".envrc",
                ~".tool-versions",
                ~".mcp.json",
                ~".gitmodules",
                ~"docs/adr/0003-x.md",
                ~"docs/ADR/0003-x.md",
                ~"_checkouts/dep/src/a.erl",
                ~"rebar.config",
                ~"apps/a/rebar.config",
                ~"rebar.config.script",
                ~"rebar.lock",
                ~"mise.toml",
                ~"opencode.json",
                ~"src/shikisha.app.src",
                ~"CLAUDE.md",
                ~"claude.md",
                ~"CLAUDE.local.md",
                ~"apps/x/CLAUDE.md",
                ~"AGENTS.md",
                <<"CLAUDE"/utf8, 16#FF0E/utf8, "md"/utf8>>
            ]
        ].

%% Every file or directory a tool loads by itself, as the box knows them,
%% is protected wherever it is, and so are mise's other configs.
loaded_test_() ->
    {[Order], []} = shikisha_orders:decode([order()], ?NOW),
    Names = [
        N
     || L <- shikisha_sandbox:loaded(), N <- [unicode:characters_to_binary(L)], is_binary(N)
    ],
    ?assertEqual(length(shikisha_sandbox:loaded()), length(Names)),
    [
        ?_assertEqual({ok, Path}, shikisha_orders:protected([Path], Order))
     || Name <- Names,
        Path <- [Name, <<"apps/a/", Name/binary>>, <<Name/binary, "/x">>]
    ] ++
        [
            ?_assertEqual({ok, Path}, shikisha_orders:protected([Path], Order))
         || Path <- [
                ~"opencode.jsonc",
                ~"mise.local.toml",
                ~"mise.ci.toml",
                ~"mise/config.toml",
                ~"_build/default/plugins/p/ebin/p.beam",
                ~"deps/x/rebar.config"
            ]
        ].

%% A rule without a trailing `/` names a file or a directory.
rule_test() ->
    {[Order], []} = shikisha_orders:decode(
        [(order())#{~"protect" => [~"src/sec"]}], ?NOW
    ),
    ?assertEqual({ok, ~"src/sec/a.erl"}, shikisha_orders:protected([~"src/sec/a.erl"], Order)),
    ?assertEqual({ok, ~"src/sec"}, shikisha_orders:protected([~"src/sec"], Order)),
    ?assertEqual(none, shikisha_orders:protected([~"src/second.erl"], Order)).

%% An order with `only` takes a change whose every path is inside it.
inside_test() ->
    {[Any], []} = shikisha_orders:decode([order()], ?NOW),
    {[Docs], []} = shikisha_orders:decode(
        [(order())#{~"only" => [~"docs/", ~"README.md"]}], ?NOW
    ),
    ?assert(shikisha_orders:inside([~"src/a.erl"], Any)),
    ?assert(shikisha_orders:inside([~"docs/a.md", ~"Docs/b/c.md", ~"README.md"], Docs)),
    ?assertNot(shikisha_orders:inside([~"docs/a.md", ~"src/a.erl"], Docs)),
    ?assertNot(shikisha_orders:inside([~"docsx/a.md"], Docs)),
    ?assertNot(shikisha_orders:inside([~"README.md.erl"], Docs)).

small_test() ->
    Paths = fun(N) -> [integer_to_binary(I) || I <- lists:seq(1, N)] end,
    ?assert(shikisha_orders:small(Paths(25), 131072)),
    ?assertNot(shikisha_orders:small(Paths(26), 10)),
    ?assertNot(shikisha_orders:small(Paths(1), 131073)).

-define(NONCE, ~"0123456789abcdef").

%% The severity is read only from the line before the verdict, with the
%% nonce of the reviewer's prompt; a tag anywhere makes it worse.
highest_test_() ->
    Review = fun(Lines) -> iolist_to_binary([[L, $\n] || L <- Lines]) end,
    Mark = fun(S) -> <<"HIGHEST ", ?NONCE/binary, ": ", S/binary>> end,
    Highest = fun(Lines) -> shikisha_orders:highest(Review(Lines), ?NONCE) end,
    [
        ?_assertEqual(none, Highest([Mark(~"none"), ~"VERDICT: ACCEPT"])),
        ?_assertEqual(
            medium,
            Highest([~"1. [MEDIUM] a", ~"2. [LOW] b", Mark(~"medium"), ~"", ~"VERDICT: ACCEPT"])
        ),
        ?_assertEqual(
            low,
            shikisha_orders:highest(<<(Mark(~"LOW"))/binary, " \r\nVERDICT: ACCEPT">>, ?NONCE)
        ),
        ?_assertEqual(high, Highest([~"1. [High] x", Mark(~"low"), ~"VERDICT: ACCEPT"])),
        ?_assertEqual(high, Highest([~"1. [ High ] x", Mark(~"low"), ~"VERDICT: ACCEPT"])),
        ?_assertEqual(
            high,
            Highest([<<16#FF3B/utf8, "HIGH", 16#FF3D/utf8, " x">>, Mark(~"low"), ~"VERDICT: ACCEPT"])
        ),
        ?_assertEqual(
            critical, Highest([~"[CRITICAL] x", ~"[HIGH] y", Mark(~"none"), ~"VERDICT: ACCEPT"])
        ),
        ?_assertEqual(unknown, Highest([Mark(~"none"), ~"later", ~"VERDICT: ACCEPT"])),
        ?_assertEqual(unknown, Highest([~"HIGHEST: none", ~"VERDICT: ACCEPT"])),
        ?_assertEqual(
            unknown, Highest([~"HIGHEST fedcba9876543210: none", ~"VERDICT: ACCEPT"])
        ),
        ?_assertEqual(unknown, Highest([~"VERDICT: ACCEPT", Mark(~"none")])),
        ?_assertEqual(unknown, Highest([Mark(~"some"), ~"VERDICT: ACCEPT"])),
        ?_assertEqual(unknown, Highest([~"VERDICT: ACCEPT"])),
        ?_assertEqual(unknown, shikisha_orders:highest(<<>>, ?NONCE)),
        ?_assertEqual(
            unknown, shikisha_orders:highest(Review([~"HIGHEST : none", ~"VERDICT: ACCEPT"]), <<>>)
        )
    ].

cleared_test_() ->
    [
        ?_assertEqual(Cleared, shikisha_orders:cleared(Severity))
     || {Severity, Cleared} <- [
            {none, true},
            {low, true},
            {medium, true},
            {high, false},
            {critical, false},
            {unknown, false}
        ]
    ].

%% The orders the config gave the daemon come back as they were taken; a
%% value that is no order is dropped.
current_test() ->
    _ = application:load(shikisha),
    {[Order], []} = shikisha_orders:decode([order()], ?NOW),
    try
        ok = application:set_env(shikisha, orders, [Order, nope, #{name => 3}]),
        ?assertEqual([Order], shikisha_orders:current()),
        ok = application:set_env(shikisha, orders, nope),
        ?assertEqual([], shikisha_orders:current())
    after
        application:unset_env(shikisha, orders)
    end,
    ?assertEqual([], shikisha_orders:current()).
