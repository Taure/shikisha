-module(shikisha_tui_tests).

-include_lib("eunit/include/eunit.hrl").

%% A paste begun while the log is out and ended in a read that is dropped
%% leaves nothing behind: the next key is a key.
dropped_paste_test() ->
    Start = <<"\e[200~", (binary:copy(~"x", 1018))/binary>>,
    Begun = shikisha_tui:dropped(<<>>, Start),
    ?assertEqual(Start, Begun),
    Ended = shikisha_tui:dropped(Begun, <<(binary:copy(~"x", 500))/binary, "\e[201~">>),
    ?assertEqual(<<>>, Ended),
    ?assertEqual({[{char, $q}], <<>>}, shikisha_screen:keys(<<Ended/binary, "q">>)).

%% What a dropped paste holds is never read as keys, however it is cut.
dropped_whole_test() ->
    Paste = <<"\e[200~a", 3, "q\e[201~">>,
    _ = [
        ?assertEqual(
            <<>>,
            shikisha_tui:dropped(
                shikisha_tui:dropped(<<>>, binary:part(Paste, 0, Cut)),
                binary:part(Paste, Cut, byte_size(Paste) - Cut)
            )
        )
     || Cut <- lists:seq(0, byte_size(Paste))
    ].
