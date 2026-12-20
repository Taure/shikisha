-module(shikisha_width).

-export([width/1, cut/2, pad/2, tail/2]).

%% How many terminal columns text takes. A grapheme cluster takes one column,
%% two when it is wide (CJK, Hangul, fullwidth forms, emoji) and none when it
%% only joins or marks. The table is an approximation of East Asian Width: a
%% terminal has the last word, and a few symbols differ between terminals.

-spec width(binary()) -> non_neg_integer().
width(Text) ->
    {_Head, _Tail, Used} = cut(Text, 2 * byte_size(Text)),
    Used.

%% The longest start of the text that fits in `Room` columns, what is left,
%% and the columns the start takes. A cluster is never split.
-spec cut(binary(), non_neg_integer()) -> {binary(), binary(), non_neg_integer()}.
cut(Text, Room) ->
    Bytes = min(Room, byte_size(Text)),
    <<Head:Bytes/binary, Tail/binary>> = Text,
    case narrow(Head) andalso alone(Tail) of
        true -> {Head, Tail, Bytes};
        false -> clusters(Text, Room, 0, 0)
    end.

%% Cut or filled with spaces to exactly `Columns`.
-spec pad(binary(), non_neg_integer()) -> binary().
pad(Text, Columns) ->
    {Head, _Tail, Used} = cut(Text, Columns),
    <<Head/binary, (binary:copy(~" ", Columns - Used))/binary>>.

%% The longest end of the text that fits in `Room` columns.
-spec tail(binary(), non_neg_integer()) -> binary().
tail(Text, Room) ->
    case width(Text) - Room of
        Over when Over =< 0 -> Text;
        Over -> dropped(cut(Text, Over), Over)
    end.

%% A wide cluster that did not fit in what had to go is dropped as well.
dropped({_Head, Tail, Over}, Over) ->
    Tail;
dropped({_Head, Tail, _Less}, _Over) ->
    {_Wide, Rest, _} = clusters(Tail, 2, 0, 0),
    Rest.

%% Printable ASCII: one byte, one column.
narrow(<<Char, Rest/binary>>) when Char >= 32, Char < 127 -> narrow(Rest);
narrow(<<>>) -> true;
narrow(_) -> false.

%% What follows does not continue the cluster before it.
alone(<<Char, _/binary>>) -> Char < 128;
alone(<<>>) -> true.

clusters(Text, Room, Bytes, Used) ->
    <<Head:Bytes/binary, Rest/binary>> = Text,
    case string:next_grapheme(Rest) of
        [Cluster | After] when is_binary(After) ->
            case Used + columns(Cluster) of
                Fits when Fits =< Room ->
                    clusters(Text, Room, byte_size(Text) - byte_size(After), Fits);
                _ ->
                    {Head, Rest, Used}
            end;
        _ ->
            {Text, <<>>, Used}
    end.

columns([Char | Marks]) when is_integer(Char) ->
    case lists:member(16#FE0F, Marks) of
        true -> 2;
        false -> columns(Char)
    end;
columns(Char) when is_integer(Char) ->
    case {joiner(Char), wide(Char)} of
        {true, _} -> 0;
        {false, true} -> 2;
        {false, false} -> 1
    end;
columns(_) ->
    1.

joiner(Char) ->
    (Char >= 16#200B andalso Char =< 16#200D) orelse Char =:= 16#2060 orelse Char =:= 16#FEFF.

wide(Char) when Char < 16#1100 -> false;
wide(Char) when Char >= 16#1100, Char =< 16#115F -> true;
wide(Char) when Char >= 16#2E80, Char =< 16#303E -> true;
wide(Char) when Char >= 16#3041, Char =< 16#4DBF -> true;
wide(Char) when Char >= 16#4E00, Char =< 16#A4CF -> true;
wide(Char) when Char >= 16#A960, Char =< 16#A97F -> true;
wide(Char) when Char >= 16#AC00, Char =< 16#D7A3 -> true;
wide(Char) when Char >= 16#F900, Char =< 16#FAFF -> true;
wide(Char) when Char >= 16#FE10, Char =< 16#FE19 -> true;
wide(Char) when Char >= 16#FE30, Char =< 16#FE6F -> true;
wide(Char) when Char >= 16#FF00, Char =< 16#FF60 -> true;
wide(Char) when Char >= 16#FFE0, Char =< 16#FFE6 -> true;
wide(Char) when Char >= 16#1F1E6, Char =< 16#1F1FF -> true;
wide(Char) when Char >= 16#1F300, Char =< 16#1F64F -> true;
wide(Char) when Char >= 16#1F680, Char =< 16#1F6FF -> true;
wide(Char) when Char >= 16#1F900, Char =< 16#1F9FF -> true;
wide(Char) when Char >= 16#1FA70, Char =< 16#1FAFF -> true;
wide(Char) when Char >= 16#20000, Char =< 16#3FFFD -> true;
wide(Char) when Char >= 16#2300, Char =< 16#2BFF -> symbol(Char);
wide(_) -> false.

%% The symbols below U+2C00 that are emoji without a variation selector.
symbol(Char) ->
    lists:member(Char, [
        16#231A,
        16#231B,
        16#23E9,
        16#23EA,
        16#23EB,
        16#23EC,
        16#23F0,
        16#23F3,
        16#25FD,
        16#25FE,
        16#2614,
        16#2615,
        16#267F,
        16#2693,
        16#26A1,
        16#26AA,
        16#26AB,
        16#26BD,
        16#26BE,
        16#26C4,
        16#26C5,
        16#26CE,
        16#26D4,
        16#26EA,
        16#26F2,
        16#26F3,
        16#26F5,
        16#26FA,
        16#26FD,
        16#2705,
        16#270A,
        16#270B,
        16#2728,
        16#274C,
        16#274E,
        16#2753,
        16#2754,
        16#2755,
        16#2757,
        16#2795,
        16#2796,
        16#2797,
        16#27B0,
        16#27BF,
        16#2B1B,
        16#2B1C,
        16#2B50,
        16#2B55
    ]) orelse (Char >= 16#2648 andalso Char =< 16#2653).
