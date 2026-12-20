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
            %% A cluster of several: a terminal may draw one glyph or each of them.
            {4, ~"👍🏽"},
            {6, ~"👨‍👩‍👧"},
            {4, ~"🇸🇪"},
            {41, <<"क"/utf8, (binary:copy(<<16#93E/utf8>>, 40))/binary>>},
            {2, <<16#1F004/utf8>>},
            {2, <<16#1F7E0/utf8>>},
            {2, <<16#1B000/utf8>>},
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
        ?_assertEqual({~"👨‍👩‍👧", ~"x", 6}, shikisha_width:cut(~"👨‍👩‍👧x", 6)),
        ?_assertEqual({~"", ~"👨‍👩‍👧x", 0}, shikisha_width:cut(~"👨‍👩‍👧x", 5)),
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

first_test_() ->
    [
        ?_assertEqual({~"a", ~"bc"}, shikisha_width:first(~"abc")),
        ?_assertEqual(
            {<<"e", 16#301/utf8>>, ~"f"}, shikisha_width:first(<<"e", 16#301/utf8, "f">>)
        ),
        ?_assertEqual({~"", ~""}, shikisha_width:first(~""))
    ].

%% Text that takes no column does not make one cut read all of it.
zero_width_test() ->
    Hidden = binary:copy(<<16#2060/utf8>>, 300000),
    Text = <<"A", Hidden/binary, "B">>,
    {Head, Tail, 1} = shikisha_width:cut(Text, 80),
    ?assertEqual(1 + 3 * (4 * 80 + 16 - 1), byte_size(Head)),
    ?assertEqual(Text, <<Head/binary, Tail/binary>>).

%% The edges of the table.
edges_test_() ->
    [
        ?_assertEqual(Columns, shikisha_width:width(<<Char/utf8>>))
     || {Columns, Char} <- [
            {2, 16#1100},
            {2, 16#115F},
            {1, 16#1160},
            {2, 16#AC00},
            {2, 16#D7A3},
            {1, 16#D7A4},
            {2, 16#20000},
            {2, 16#2648},
            {2, 16#2653},
            {1, 16#2654},
            {0, 16#2060},
            {0, 16#FEFF},
            {1, 16#2061},
            {2, 16#1F000},
            {2, 16#1FAFF},
            {1, 16#1FB00}
        ]
    ].
