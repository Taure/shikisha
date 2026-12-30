-module(shikisha_flow_gh_tests).

-include_lib("eunit/include/eunit.hrl").

pr_test_() ->
    [
        ?_assertEqual(
            {ok, ~"https://github.com/Taure/shikisha/pull/64"},
            shikisha_flow_gh:pr(~"https://github.com/Taure/shikisha/pull/64")
        ),
        ?_assertEqual(
            {ok, ~"https://github.com/o/r.x/pull/1"},
            shikisha_flow_gh:pr(~"https://github.com/o/r.x/pull/1")
        )
    ] ++
        [
            ?_assertEqual(error, shikisha_flow_gh:pr(Url))
         || Url <- [
                ~"--repo=x",
                ~"https://example.invalid/pull/1",
                ~"http://github.com/o/r/pull/1",
                ~"https://github.com/o/r/pull/0",
                ~"https://github.com/o/r/pull/1/files",
                ~"https://github.com/o/r/pull/1\n",
                ~"https://github.com/-o/r/pull/1",
                ~"https://github.com/o/r/issues/1",
                ~"https://github.com/o/../pull/1x",
                <<>>
            ]
        ].

opened_test_() ->
    [
        ?_assertEqual(
            {ok, ~"https://github.com/o/r/pull/7"},
            shikisha_flow_gh:opened(~"Creating pull request\nhttps://github.com/o/r/pull/7\n")
        ),
        ?_assertEqual(
            {ok, ~"https://github.com/o/r/pull/3"},
            shikisha_flow_gh:opened(
                ~"a pull request for branch \"flow/x\" into branch \"main\" already exists:\r\nhttps://github.com/o/r/pull/3\r\n"
            )
        ),
        ?_assertEqual(
            error, shikisha_flow_gh:opened(~"see https://github.com/o/r/pull/7 for it\n")
        ),
        ?_assertEqual(error, shikisha_flow_gh:opened(~"https://example.invalid/pull/1\n")),
        ?_assertEqual(error, shikisha_flow_gh:opened(<<>>))
    ].

%% Only a flow's own branch is ever opened or pushed.
branch_test_() ->
    [
        ?_assertMatch({error, _}, shikisha_flow_gh:open(~"/tmp", ~"main", ~"t", ~"/tmp/b")),
        ?_assertMatch({error, _}, shikisha_flow_git:push(~"/tmp", ~"main", ~"HEAD")),
        ?_assertMatch({error, _}, shikisha_flow_git:push(~"/tmp", ~"--force", ~"HEAD"))
    ].

repo_test_() ->
    [
        ?_assertEqual({ok, ~"o/r"}, shikisha_flow_gh:repo(~"https://github.com/o/r")),
        ?_assertEqual({ok, ~"o/r"}, shikisha_flow_gh:repo(~"https://github.com/o/r.git")),
        ?_assertEqual(
            {ok, ~"Taure/shi.ki"}, shikisha_flow_gh:repo(~"git@github.com:Taure/shi.ki.git")
        ),
        ?_assertEqual({ok, ~"o/r"}, shikisha_flow_gh:repo(~"ssh://git@github.com/o/r.git")),
        ?_assertEqual(error, shikisha_flow_gh:repo(~"https://example.com/o/r")),
        ?_assertEqual(error, shikisha_flow_gh:repo(~"https://github.com/o/r/x")),
        ?_assertEqual(error, shikisha_flow_gh:repo(~"https://github.com/-o/r")),
        ?_assertEqual(error, shikisha_flow_gh:repo(~"/srv/origin")),
        ?_assertEqual(error, shikisha_flow_gh:repo(~"https://github.com/o/..")),
        ?_assertEqual(error, shikisha_flow_gh:repo(~"https://github.com/o/.")),
        ?_assertEqual(error, shikisha_flow_gh:repo(~"https://github.com/o/.git")),
        ?_assertEqual(error, shikisha_flow_gh:repo(~"https://github.com/o/b.git.git")),
        ?_assertEqual(error, shikisha_flow_gh:repo(~"https://github.com/o/r\n"))
    ].

classify_test_() ->
    Check = fun(Bucket) -> #{~"name" => Bucket, ~"bucket" => Bucket} end,
    [
        ?_assertEqual(none, shikisha_flow_gh:classify([])),
        ?_assertEqual(pass, shikisha_flow_gh:classify([Check(~"pass"), Check(~"skipping")])),
        ?_assertEqual(pending, shikisha_flow_gh:classify([Check(~"pass"), Check(~"pending")])),
        ?_assertEqual(pending, shikisha_flow_gh:classify([#{~"bucket" => ~"new"}])),
        ?_assertEqual(pending, shikisha_flow_gh:classify([42])),
        ?_assertEqual(
            {fail, [~"fail", ~"cancel"]},
            shikisha_flow_gh:classify([Check(~"fail"), Check(~"pending"), Check(~"cancel")])
        ),
        ?_assertEqual(
            {fail, [~"-", ~"a"]},
            shikisha_flow_gh:classify([
                #{~"bucket" => ~"fail", ~"name" => 7},
                #{~"bucket" => ~"fail", ~"name" => ~"a\nb"}
            ])
        )
    ].

%% Without gh, nothing is run and nothing crashes; a URL that is not a pull
%% request of github.com never reaches gh.
no_gh_test_() ->
    {setup,
        fun() ->
            application:load(shikisha),
            application:set_env(shikisha, gh_cmd, ["no-such-gh"])
        end,
        fun(_) -> application:unset_env(shikisha, gh_cmd) end, [
            ?_assertEqual({error, no_gh}, shikisha_flow_gh:command()),
            ?_assertEqual(
                {error, no_gh}, shikisha_flow_gh:checks(~"https://github.com/o/r/pull/1")
            ),
            ?_assertEqual({error, not_a_pr}, shikisha_flow_gh:checks(~"--help")),
            ?_assertEqual({error, not_a_pr}, shikisha_flow_gh:state(~"--help")),
            ?_assertMatch({error, _}, shikisha_flow_gh:merge(~"--help")),
            ?_assertMatch({error, _}, shikisha_flow_gh:merge(~"https://github.com/o/r/pull/1")),
            %% A head that is no full commit id never reaches gh, nor merges unmatched.
            [
                ?_assertEqual(
                    {error, ~"not a commit to match"},
                    shikisha_flow_gh:merge(~"https://github.com/o/r/pull/1", Head)
                )
             || Head <- [
                    ~"abc",
                    ~"--match-head-commit-xxxxxxxxxxxxxxxxxxxxxxxx",
                    ~"0123456789ABCDEF0123456789abcdef01234567",
                    <<>>
                ]
            ]
        ]}.
