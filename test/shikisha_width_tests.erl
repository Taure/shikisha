-module(shikisha_width_tests).

-include_lib("eunit/include/eunit.hrl").

width_test_() ->
    [
        ?_assertEqual(Columns, shikisha_width:width(Text))
     || {Columns, Text} <- [
            {0, ~""},
            {5, ~"hello"},
            {5, ~"héllo"},
            {1, <<"e", 16#301/utf8>>},
            {6, ~"日本語"},
            {4, ~"한글"},
            {4, ~"ＡＢ"},
            {2, ~"✅"},
            {1, ~"✓"},
            {1, ~"─"},
            {1, ~"⏺"},
            {2, ~"👍"},
            {2, ~"👍🏽"},
            {2, ~"👨‍👩‍👧"},
            {2, ~"🇸🇪"},
            {2, <<16#26A0/utf8, 16#FE0F/utf8>>},
            {1, <<16#26A0/utf8>>},
            {0, <<16#200B/utf8>>},
            {2, <<"a", 16#200D/utf8, "b">>},
            {7, ~"a日b本c"}
        ]
    ].

cut_test_() ->
    [
        ?_assertEqual({~"hel", ~"lo", 3}, shikisha_width:cut(~"hello", 3)),
        ?_assertEqual({~"hello", ~"", 5}, shikisha_width:cut(~"hello", 9)),
        ?_assertEqual({~"", ~"hello", 0}, shikisha_width:cut(~"hello", 0)),
        ?_assertEqual({~"", ~"", 0}, shikisha_width:cut(~"", 4)),
        ?_assertEqual({~"日", ~"本語", 2}, shikisha_width:cut(~"日本語", 3)),
        ?_assertEqual({~"日本", ~"語", 4}, shikisha_width:cut(~"日本語", 4)),
        ?_assertEqual({~"", ~"日本語", 0}, shikisha_width:cut(~"日本語", 1)),
        ?_assertEqual({~"a", ~"日b", 1}, shikisha_width:cut(~"a日b", 2)),
        ?_assertEqual({~"hé", ~"llo", 2}, shikisha_width:cut(~"héllo", 2)),
        %% A cluster is never split, not even where ASCII ends.
        ?_assertEqual(
            {~"ab", <<"e", 16#301/utf8, "f">>, 2},
            shikisha_width:cut(<<"abe", 16#301/utf8, "f">>, 2)
        ),
        ?_assertEqual(
            {<<"abe", 16#301/utf8>>, ~"f", 3}, shikisha_width:cut(<<"abe", 16#301/utf8, "f">>, 3)
        ),
        ?_assertEqual({~"👨‍👩‍👧", ~"x", 2}, shikisha_width:cut(~"👨‍👩‍👧x", 2)),
        ?_assertEqual({<<"ab", 255>>, ~"", 2}, shikisha_width:cut(<<"ab", 255>>, 9))
    ].

pad_test_() ->
    [
        ?_assertEqual(~"ab   ", shikisha_width:pad(~"ab", 5)),
        ?_assertEqual(~"abcde", shikisha_width:pad(~"abcdefg", 5)),
        ?_assertEqual(~"日本 ", shikisha_width:pad(~"日本語", 5)),
        ?_assertEqual(~"日本語", shikisha_width:pad(~"日本語", 6)),
        ?_assertEqual(~"", shikisha_width:pad(~"日本語", 0))
    ].

tail_test_() ->
    [
        ?_assertEqual(~"hello", shikisha_width:tail(~"hello", 5)),
        ?_assertEqual(~"llo", shikisha_width:tail(~"hello", 3)),
        ?_assertEqual(~"", shikisha_width:tail(~"hello", 0)),
        ?_assertEqual(~"本語", shikisha_width:tail(~"日本語", 4)),
        ?_assertEqual(~"語", shikisha_width:tail(~"日本語", 3)),
        ?_assertEqual(~"b語", shikisha_width:tail(~"a日b語", 3)),
        ?_assertEqual(~"語", shikisha_width:tail(~"a日語", 3))
    ].

big_test() ->
    Big = binary:copy(~"日本語 text ", 20000),
    {Head, Tail, 100} = shikisha_width:cut(Big, 100),
    ?assertEqual(Big, <<Head/binary, Tail/binary>>),
    ?assertEqual(240000, shikisha_width:width(Big)).
