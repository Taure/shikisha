-module(shikisha_tui_tests).

-include_lib("eunit/include/eunit.hrl").

%% A paste past the cap is skipped to its end, never read as keys, however
%% its end is cut across reads.
read_overflow_test() ->
    Big = <<"\e[200~", (binary:copy(~"x", 1 bsl 20))/binary>>,
    {[], Skip} = shikisha_tui:read(<<>>, Big, 0),
    ?assertMatch({skip, _, 0}, Skip),
    {[], Still} = shikisha_tui:read(Skip, ~"a q x", 10),
    ?assertMatch({skip, _, 10}, Still),
    ?assertEqual({[{char, $q}], <<>>}, shikisha_tui:read(Still, ~"aa\e[201~q", 20)),
    {[], Half} = shikisha_tui:read(Still, ~"aa\e[20", 20),
    ?assertEqual({[{char, $q}], <<>>}, shikisha_tui:read(Half, ~"1~q", 30)).

%% A skip that hears nothing for a while ends: the next key is a key.
read_gap_test() ->
    {[], Skip} = shikisha_tui:read(<<>>, <<"\e[200~", (binary:copy(~"x", 1 bsl 20))/binary>>, 0),
    ?assertEqual({[{char, $q}], <<>>}, shikisha_tui:read(Skip, ~"q", 5000)).

%% The start of a paste cut across two reads is still a paste.
read_split_start_test() ->
    {[{char, $x}], Rest} = shikisha_tui:read(<<>>, ~"x\e[20", 0),
    ?assertEqual({[{paste, ~"ad"}], <<>>}, shikisha_tui:read(Rest, ~"0~ad\e[201~", 0)).

%% An Esc at the end of a read waits for the next one: alone it is the key,
%% and a paste it starts is still a paste.
read_esc_test() ->
    ?assertEqual({[{char, $x}], ~"\e"}, shikisha_tui:read(<<>>, ~"x\e", 0)),
    ?assertEqual({[esc, {char, $x}], <<>>}, shikisha_tui:read(<<>>, ~"\ex", 0)),
    {[], Held} = shikisha_tui:read(<<>>, ~"\e", 0),
    ?assertEqual({[{paste, ~"aq"}], <<>>}, shikisha_tui:read(Held, <<"[200~a", 3, "q\e[201~">>, 0)),
    ?assertEqual({[esc, {char, $j}], <<>>}, shikisha_tui:read(Held, ~"j", 0)),
    %% A sequence left unfinished, as after Alt+[, does not swallow the start
    %% of a paste that follows.
    {[], Csi} = shikisha_tui:read(<<>>, ~"\e[", 0),
    ?assertEqual({[{paste, ~"ad"}], <<>>}, shikisha_tui:read(Csi, ~"\e[200~ad\e[201~", 0)).
