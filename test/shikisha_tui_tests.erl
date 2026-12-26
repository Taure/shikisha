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

%% A paste begun while the log is out and ended in a read that is dropped
%% leaves nothing behind: the next key is a key.
dropped_paste_test() ->
    Start = <<"\e[200~", (binary:copy(~"x", 1018))/binary>>,
    {[], Begun} = shikisha_tui:read(<<>>, Start, 0),
    ?assertEqual(Start, Begun),
    {[{paste, _}], Ended} = shikisha_tui:read(
        Begun, <<(binary:copy(~"x", 500))/binary, "\e[201~">>, 0
    ),
    ?assertEqual(<<>>, Ended),
    ?assertEqual({[{char, $q}], <<>>}, shikisha_tui:read(Ended, ~"q", 0)).

%% What a paste holds is never read as keys, however it is cut.
read_whole_test() ->
    Paste = <<"\e[200~a", 3, "q\e[201~">>,
    _ = [
        ?assertMatch(
            {[{paste, ~"aq"}], <<>>},
            begin
                {[], Rest} = shikisha_tui:read(<<>>, binary:part(Paste, 0, Cut), 0),
                shikisha_tui:read(Rest, binary:part(Paste, Cut, byte_size(Paste) - Cut), 0)
            end
        )
     || Cut <- lists:seq(1, byte_size(Paste) - 1)
    ].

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
    ?assertEqual({[{paste, ~"ad"}], <<>>}, shikisha_tui:read(Csi, ~"\e[200~ad\e[201~", 0)),
    %% An Esc that nothing followed is the key once its wait runs out.
    {[esc], Pressed} = shikisha_tui:fired(Held, 1000),
    ?assertEqual({esc, 1000, <<>>, true}, Pressed),
    %% The rest of a paste start that comes after that is still a paste,
    %% whole or split anywhere, up to the end of the gap, and keys are keys.
    Paste = ~"[200~ad\e[201~",
    ?assertEqual({[{paste, ~"ad"}], <<>>}, shikisha_tui:read(Pressed, Paste, 3000)),
    [
        ?assertEqual(
            {[{paste, ~"ad"}], <<>>},
            begin
                {[], Part} = shikisha_tui:read(Pressed, binary:part(Paste, 0, Cut), 1100),
                shikisha_tui:read(Part, binary:part(Paste, Cut, byte_size(Paste) - Cut), 1200)
            end
        )
     || Cut <- lists:seq(1, 4)
    ],
    ?assertMatch({[{char, $[}, {char, $2} | _], <<>>}, shikisha_tui:read(Pressed, ~"[200~", 3001)),
    ?assertEqual({[{char, $j}], <<>>}, shikisha_tui:read(Pressed, ~"j", 1100)),
    %% What waits as the start of a paste and is not one is keys: when
    %% another key follows, and when the wait runs out.
    {[], Bracket} = shikisha_tui:read(Pressed, ~"[", 1100),
    ?assertEqual({[{char, $[}, {char, $j}], <<>>}, shikisha_tui:read(Bracket, ~"j", 1150)),
    ?assertEqual({[{char, $[}], <<>>}, shikisha_tui:fired(Bracket, 3100)),
    %% After the scrollback, what came before the frame was back is no keys,
    %% but the paste it starts is still a paste.
    {esc, At, Started, true} = Bracket,
    Quiet = {esc, At, Started, false},
    ?assertEqual({[{char, $j}], <<>>}, shikisha_tui:read(Quiet, ~"j", 1150)),
    ?assertEqual({[], <<>>}, shikisha_tui:fired(Quiet, 3100)),
    ?assertEqual({[{paste, ~"ad"}], <<>>}, shikisha_tui:read(Quiet, ~"200~ad\e[201~", 1200)),
    ?assertMatch({esc, 1000, ~"[", false}, shikisha_tui:dropped(Bracket)),
    %% An Esc that brought the frame back leaves nothing to drop: a [ typed
    %% after it is the key.
    {esc, _, <<>>, true} = Back = shikisha_tui:dropped(~"\e"),
    {[], Typed} = shikisha_tui:read(setelement(2, Back, 1000), ~"[", 1100),
    ?assertEqual({[{char, $[}], <<>>}, shikisha_tui:fired(Typed, 3100)),
    %% What waits for the rest of a paste has a timer, and is a paste when
    %% the rest comes before it fires, even past the gap.
    ?assertMatch(
        #{held := Ref} when is_reference(Ref), shikisha_tui:held(#{unread => Bracket, held => none})
    ),
    ?assertMatch(#{held := none}, shikisha_tui:held(#{unread => Quiet, held => none})),
    {[], Late} = shikisha_tui:read(Pressed, ~"[", 2900),
    ?assertEqual({[{paste, ~"ad"}], <<>>}, shikisha_tui:read(Late, ~"200~ad\e[201~", 3100)).

%% The start of a paste that stops short, as after Alt+[, waits only as long
%% as an Esc: then it is an Esc, what came after it is keys, and the next key
%% is a key, not the end of a sequence. The rest of a paste start is still a
%% paste in the gap.
read_held_start_test() ->
    _ = [
        ?assertMatch(
            #{held := Ref} when is_reference(Ref),
            shikisha_tui:held(#{unread => Start, held => none})
        )
     || Start <- [~"\e[", ~"\e[2", ~"\e[20", ~"\e[200"]
    ],
    {[], Alt} = shikisha_tui:read(<<>>, ~"\e[", 0),
    {[esc], Fired} = shikisha_tui:fired(Alt, 1000),
    ?assertEqual({esc, 1000, ~"[", true}, Fired),
    ?assertMatch(
        #{held := Ref} when is_reference(Ref), shikisha_tui:held(#{unread => Fired, held => none})
    ),
    ?assertEqual({[{char, $[}, {char, $j}], <<>>}, shikisha_tui:read(Fired, ~"j", 1100)),
    ?assertEqual({[{char, $[}], <<>>}, shikisha_tui:fired(Fired, 3100)),
    ?assertEqual({[{paste, ~"ad"}], <<>>}, shikisha_tui:read(Fired, ~"200~ad\e[201~", 1100)),
    {[], Most} = shikisha_tui:read(<<>>, ~"\e[200", 0),
    {[esc], Short} = shikisha_tui:fired(Most, 1000),
    ?assertEqual({[{paste, ~"ad"}], <<>>}, shikisha_tui:read(Short, ~"~ad\e[201~", 1100)).

%% A paste whose end does not come keeps the console deaf only until a gap:
%% then it is dropped, what still comes of it is skipped, and after another
%% gap a key is a key.
read_unfinished_paste_test() ->
    {[], Open} = shikisha_tui:read(<<>>, ~"\e[200~abc", 0),
    ?assertMatch(
        #{held := Ref} when is_reference(Ref), shikisha_tui:held(#{unread => Open, held => none})
    ),
    {[], Skip} = shikisha_tui:fired(Open, 2000),
    ?assertMatch({skip, _, 2000}, Skip),
    ?assertMatch(#{held := none}, shikisha_tui:held(#{unread => Skip, held => none})),
    ?assertMatch({[], {skip, _, 3000}}, shikisha_tui:read(Skip, ~"a q", 3000)),
    ?assertEqual({[{char, $q}], <<>>}, shikisha_tui:read(Skip, ~"de\e[201~q", 3000)),
    ?assertEqual({[{char, $q}], <<>>}, shikisha_tui:read(Skip, ~"q", 4500)).

%% The title is written when what waits changes, and holds only a number.
title_test() ->
    ?assertEqual({~"\e]0;shikisha\a", 0}, shikisha_tui:title(0, none)),
    ?assertEqual({[], 0}, shikisha_tui:title(0, 0)),
    {Title, 2} = shikisha_tui:title(2, 0),
    ?assertEqual(~"\e]0;shikisha · 2 waiting\a", iolist_to_binary(Title)),
    ?assertEqual({[], 2}, shikisha_tui:title(2, 2)).
