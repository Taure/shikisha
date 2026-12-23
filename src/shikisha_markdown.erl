-module(shikisha_markdown).

-export([render/1]).

-define(INLINE_MAX, 4000).
-define(RULE_WIDTH, 40).
-define(ASCII_PUNCT(Char),
    ((Char >= $! andalso Char =< $/) orelse
        (Char >= $: andalso Char =< $@) orelse
        (Char >= $[ andalso Char =< $`) orelse
        (Char >= ${ andalso Char =< $~))
).

-type line() :: shikisha_screen:line().
-type style() :: [shikisha_screen:sgr()].

-spec render(binary()) -> [line()].
render(Text) ->
    prose(binary:split(Text, ~"\n", [global])).

prose([Line | Lines]) ->
    case fence(Line) of
        nomatch -> text(Line, Lines);
        {Fence, Language} -> code(Lines, Fence, Language, code)
    end;
prose([]) ->
    [].

%% A table is a header row and a delimiter row with as many cells, then the
%% rows after them that have a pipe.
text(Line, [Next | Rest] = Lines) ->
    Head = cells(Line),
    case aligns(Next) of
        Aligns when Aligns =/= [], length(Aligns) =:= length(Head) ->
            {Body, After} = body(Rest, length(Aligns)),
            table(Head, Aligns, Body) ++ prose(After);
        _ ->
            [block(Line) | prose(Lines)]
    end;
text(Line, []) ->
    [block(Line)].

body([Line | Lines] = All, Count) ->
    case cells(Line) =/= [] andalso fence(Line) =:= nomatch of
        true ->
            {Body, After} = body(Lines, Count),
            {[fit(cells(Line), Count) | Body], After};
        false ->
            {[], All}
    end;
body([], _Count) ->
    {[], []}.

fit(Cells, Count) when length(Cells) >= Count ->
    lists:sublist(Cells, Count);
fit(Cells, Count) ->
    Cells ++ lists:duplicate(Count - length(Cells), <<>>).

cells(Line) ->
    Text = trim(Line, both, " \t\r"),
    case binary:match(Text, ~"|") of
        nomatch -> [];
        _ -> [trim(Cell, both, " \t") || Cell <- split(edges(Text), <<>>)]
    end.

edges(<<$|, Text/binary>>) -> last(Text);
edges(Text) -> last(Text).

last(<<>>) ->
    <<>>;
last(Text) ->
    Size = byte_size(Text) - 1,
    case Text of
        <<Inner:Size/binary, $|>> when Size =:= 0 -> Inner;
        <<Inner:Size/binary, $|>> when binary_part(Inner, Size - 1, 1) =/= <<$\\>> -> Inner;
        _ -> Text
    end.

split(<<$\\, $|, Rest/binary>>, Cell) -> split(Rest, <<Cell/binary, $|>>);
split(<<$|, Rest/binary>>, Cell) -> [Cell | split(Rest, <<>>)];
split(<<Byte, Rest/binary>>, Cell) -> split(Rest, <<Cell/binary, Byte>>);
split(<<>>, Cell) -> [Cell].

aligns(Line) ->
    Aligns = [align(Cell) || Cell <- cells(Line)],
    case lists:member(nomatch, Aligns) of
        true -> [];
        false -> Aligns
    end.

align(<<$:, Rest/binary>>) -> dashes(Rest, left, center);
align(Cell) -> dashes(Cell, left, right).

dashes(<<>>, _Plain, _Colon) ->
    nomatch;
dashes(Text, Plain, Colon) ->
    Size = byte_size(Text) - 1,
    case Text of
        <<Dashes:Size/binary, $:>> -> only(Dashes, Colon);
        _ -> only(Text, Plain)
    end.

only(Dashes, Align) ->
    case Dashes =/= <<>> andalso run(Dashes, $-) =:= byte_size(Dashes) of
        true -> Align;
        false -> nomatch
    end.

table(Head, Aligns, Body) ->
    Rows = [
        [cell(Cell, Style) || Cell <- Row]
     || {Row, Style} <- [{Head, [bold]} | [{Row, []} || Row <- Body]]
    ],
    Widths = widths(Rows),
    [Header | Lines] = [row(Row, Widths, Aligns) || Row <- Rows],
    [Header, [{[dim], ruler(Widths)}] | Lines].

ruler([Width]) -> binary:copy(~"─", Width);
ruler([Width | Widths]) -> <<(ruler([Width]))/binary, "─┼─"/utf8, (ruler(Widths))/binary>>.

cell(Text, Style) when byte_size(Text) > ?INLINE_MAX ->
    width([{Style, Text}]);
cell(Text, Style) ->
    width(inline(<<>>, Text, Style)).

width(Spans) ->
    {Spans, shikisha_width:width(iolist_to_binary([Text || {_, Text} <- Spans]))}.

widths([Row]) ->
    [Width || {_, Width} <- Row];
widths([Row | Rows]) ->
    [max(Width, Most) || {{_, Width}, Most} <- lists:zip(Row, widths(Rows))].

row(Cells, Widths, Aligns) ->
    Padded = [pad(Cell, Width, Align) || {Cell, Width, Align} <- lists:zip3(Cells, Widths, Aligns)],
    joined(Padded).

joined([Cell]) -> Cell;
joined([Cell | Cells]) -> Cell ++ [{[dim], ~" │ "} | joined(Cells)].

pad({Spans, Used}, Width, Align) ->
    Gap = Width - Used,
    {Before, After} =
        case Align of
            left -> {0, Gap};
            right -> {Gap, 0};
            center -> {Gap div 2, Gap - Gap div 2}
        end,
    blank(Before) ++ Spans ++ blank(After).

blank(0) -> [];
blank(Count) -> [{[], binary:copy(~" ", Count)}].

code([Line | Lines], Fence, Language, State) ->
    case ends(Line, Fence) of
        true ->
            prose(Lines);
        false ->
            {Spans, Next} = shikisha_highlight:line(Language, Line, State),
            [[{[dim], ~"  ▏ "} | Spans] | code(Lines, Fence, Language, Next)]
    end;
code([], _Fence, _Language, _State) ->
    [].

fence(Line) ->
    case trim(Line, leading, " \t") of
        <<Char, Char, Char, _/binary>> = Text when Char =:= $`; Char =:= $~ ->
            Length = run(Text, Char),
            <<_:Length/binary, Info/binary>> = Text,
            case Char =:= $` andalso binary:match(Info, ~"`") =/= nomatch of
                true -> nomatch;
                false -> {{Char, Length}, shikisha_highlight:language(Info)}
            end;
        _ ->
            nomatch
    end.

ends(Line, {Char, Length}) ->
    Text = trim(Line, both, " \t\r"),
    Run = run(Text, Char),
    Run >= Length andalso Run =:= byte_size(Text).

run(<<Char, Rest/binary>>, Char) -> 1 + run(Rest, Char);
run(_Text, _Char) -> 0.

-spec block(binary()) -> line().
block(Line) when byte_size(Line) > ?INLINE_MAX ->
    [{[], Line}];
block(Line) ->
    Text = trim(Line, leading, " \t"),
    Indent = binary:part(Line, 0, byte_size(Line) - byte_size(Text)),
    case {Text, rule(Text)} of
        {<<>>, _} ->
            [];
        {_, true} ->
            [{[dim], binary:copy(~"─", ?RULE_WIDTH)}];
        {<<"> ", Quote/binary>>, _} ->
            [{[dim], <<Indent/binary, "▏ "/utf8>>} | block(Quote)];
        {<<">", Quote/binary>>, _} ->
            [{[dim], <<Indent/binary, "▏ "/utf8>>} | block(Quote)];
        {<<Bullet, " ", Item/binary>>, _} when Bullet =:= $-; Bullet =:= $*; Bullet =:= $+ ->
            [{[cyan], <<Indent/binary, "• "/utf8>>} | inline(<<>>, Item, [])];
        {<<"#", _/binary>>, _} ->
            heading(Indent, Text);
        _ ->
            inline(Indent, Text, [])
    end.

rule(Text) ->
    case binary:replace(Text, [~" ", ~"\t", ~"\r"], <<>>, [global]) of
        <<Char, Char, Char, _/binary>> = Marks when Char =:= $-; Char =:= $*; Char =:= $_ ->
            run(Marks, Char) =:= byte_size(Marks);
        _ ->
            false
    end.

heading(Indent, Text) ->
    Level = run(Text, $#),
    case Text of
        <<_:Level/binary, " ", Title/binary>> when Level =< 6 ->
            inline(Indent, trim(Title, both, " \t\r"), [bold, magenta]);
        _ ->
            inline(Indent, Text, [])
    end.

-spec inline(binary(), binary(), style()) -> line().
inline(Prefix, Text, Style) ->
    scan(Text, Style, $\s, [], Prefix).

scan(<<>>, Style, _Prev, _Dead, Acc) ->
    span(Style, Acc);
scan(<<$\\, Char, Rest/binary>>, Style, _Prev, Dead, Acc) when ?ASCII_PUNCT(Char) ->
    scan(Rest, Style, Char, Dead, <<Acc/binary, Char>>);
scan(<<$`, _/binary>> = Text, Style, _Prev, Dead, Acc) ->
    case ticks(Text) of
        {code, Code, Rest} ->
            span(Style, Acc) ++ [{add([cyan], Style), Code} | scan(Rest, Style, $`, Dead, <<>>)];
        {text, Ticks, Rest} ->
            scan(Rest, Style, $`, Dead, <<Acc/binary, Ticks/binary>>)
    end;
scan(<<"[", Rest/binary>>, Style, _Prev, Dead, Acc) ->
    case anchor(Rest) of
        {Label, Url, After} ->
            span(Style, Acc) ++
                scan(Label, add([underline], Style), $[, [], <<>>) ++
                [{add([dim], Style), <<" (", Url/binary, ")">>} || Url =/= Label] ++
                scan(After, Style, $), Dead, <<>>);
        nomatch ->
            scan(Rest, Style, $[, Dead, <<Acc/binary, "[">>)
    end;
scan(<<"***", Rest/binary>>, Style, Prev, Dead, Acc) ->
    emph(~"***", [bold, italic], Rest, Style, Prev, Dead, Acc);
scan(<<"**", Rest/binary>>, Style, Prev, Dead, Acc) ->
    emph(~"**", [bold], Rest, Style, Prev, Dead, Acc);
scan(<<"__", Rest/binary>>, Style, Prev, Dead, Acc) ->
    emph(~"__", [bold], Rest, Style, Prev, Dead, Acc);
scan(<<"~~", Rest/binary>>, Style, Prev, Dead, Acc) ->
    emph(~"~~", [strike], Rest, Style, Prev, Dead, Acc);
scan(<<"*", Rest/binary>>, Style, Prev, Dead, Acc) ->
    emph(~"*", [italic], Rest, Style, Prev, Dead, Acc);
scan(<<"_", Rest/binary>>, Style, Prev, Dead, Acc) ->
    emph(~"_", [italic], Rest, Style, Prev, Dead, Acc);
scan(<<Char/utf8, Rest/binary>>, Style, _Prev, Dead, Acc) ->
    scan(Rest, Style, Char, Dead, <<Acc/binary, Char/utf8>>);
scan(<<Byte, Rest/binary>>, Style, _Prev, Dead, Acc) ->
    scan(Rest, Style, $\s, Dead, <<Acc/binary, Byte>>).

emph(Mark, Added, Rest, Style, Prev, Dead, Acc) ->
    Char = binary:last(Mark),
    Size = byte_size(Mark),
    Found =
        case opens(Mark, Prev, next(Rest)) andalso not lists:member(Mark, Dead) of
            true -> closer(Mark, Rest, 0, Char);
            false -> closed
        end,
    case Found of
        closed ->
            scan(Rest, Style, Char, Dead, <<Acc/binary, Mark/binary>>);
        nomatch ->
            scan(Rest, Style, Char, [Mark | Dead], <<Acc/binary, Mark/binary>>);
        At ->
            <<Inner:At/binary, _:Size/binary, After/binary>> = Rest,
            span(Style, Acc) ++
                scan(Inner, add(Added, Style), Char, [], <<>>) ++
                scan(After, Style, Char, Dead, <<>>)
    end.

closer(_Mark, <<>>, _At, _Prev) ->
    nomatch;
closer(Mark, <<$\\, Char, Rest/binary>>, At, _Prev) when ?ASCII_PUNCT(Char) ->
    closer(Mark, Rest, At + 2, Char);
closer(Mark, <<$`, _/binary>> = Text, At, _Prev) ->
    {_, _, Rest} = ticks(Text),
    closer(Mark, Rest, At + byte_size(Text) - byte_size(Rest), $`);
closer(Mark, Text, At, Prev) ->
    case At > 0 andalso closing(Mark, Text, Prev) of
        true ->
            At;
        false ->
            {Char, Rest} = pop(Text),
            closer(Mark, Rest, At + byte_size(Text) - byte_size(Rest), Char)
    end.

closing(Mark, Text, Prev) ->
    Size = byte_size(Mark),
    case Text of
        <<Mark:Size/binary, After/binary>> -> closes(Mark, Prev, next(After));
        _ -> false
    end.

pop(<<Char/utf8, Rest/binary>>) -> {Char, Rest};
pop(<<_, Rest/binary>>) -> {$\s, Rest}.

next(<<Char/utf8, _/binary>>) -> Char;
next(_) -> $\s.

opens(Mark, Prev, Next) ->
    left(Prev, Next) andalso
        (not under(Mark) orelse not right(Prev, Next) orelse punct(Prev)).

closes(<<Char, _/binary>> = Mark, Prev, Next) ->
    Prev =/= Char andalso Next =/= Char andalso right(Prev, Next) andalso
        (not under(Mark) orelse not left(Prev, Next) orelse punct(Next)).

left(Prev, Next) ->
    not space(Next) andalso (not punct(Next) orelse space(Prev) orelse punct(Prev)).

right(Prev, Next) ->
    not space(Prev) andalso (not punct(Prev) orelse space(Next) orelse punct(Next)).

under(<<$_, _/binary>>) -> true;
under(_) -> false.

space(Char) ->
    Char =:= $\s orelse Char =:= $\t orelse Char =:= $\r orelse Char =:= 16#A0.

punct(Char) when ?ASCII_PUNCT(Char) -> true;
punct(Char) when Char >= 16#2010, Char =< 16#205E -> true;
punct(Char) when Char >= 16#3001, Char =< 16#303F -> true;
punct(_) -> false.

ticks(Text) ->
    Length = run(Text, $`),
    <<Ticks:Length/binary, After/binary>> = Text,
    case binary:split(After, Ticks) of
        [Code, Rest] -> {code, unpad(Code), Rest};
        [After] -> {text, Ticks, After}
    end.

unpad(<<" ", Rest/binary>> = Code) when byte_size(Rest) > 1 ->
    Size = byte_size(Rest) - 1,
    case Rest of
        <<Inner:Size/binary, " ">> -> Inner;
        _ -> Code
    end;
unpad(Code) ->
    Code.

anchor(Text) ->
    maybe
        [Label, Tail] ?= binary:split(Text, ~"]("),
        nomatch ?= binary:match(Label, [~"[", ~"]"]),
        [Target, After] ?= binary:split(Tail, ~")"),
        [Url | _] = binary:split(Target, ~" "),
        true ?= Label =/= <<>> andalso Url =/= <<>>,
        {Label, Url, After}
    else
        _ -> nomatch
    end.

-spec trim(binary(), leading | both, string()) -> binary().
trim(Text, Where, Spaces) ->
    case string:trim(Text, Where, Spaces) of
        Trimmed when is_binary(Trimmed) -> Trimmed
    end.

span(_Style, <<>>) -> [];
span(Style, Text) -> [{Style, Text}].

add(Added, Style) ->
    lists:usort(Added ++ Style).
