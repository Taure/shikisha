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
            ?_assertMatch({error, _}, shikisha_flow_gh:merge(~"https://github.com/o/r/pull/1"))
        ]}.
