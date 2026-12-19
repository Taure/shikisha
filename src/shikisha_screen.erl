-module(shikisha_screen).

-export([new/2, keys/1, settle/2, key/3, alert/2, frame/3, paint/1, reason/1]).

-type id() :: shikisha_session:id().
-type kind() :: message | reason | directory | {prompt, binary(), binary()}.
-type mode() :: normal | {input, kind(), binary()}.
-type ui() :: #{
    selected := id() | undefined,
    mode := mode(),
    scroll := non_neg_integer(),
    note := binary(),
    cwd := binary(),
    home := binary()
}.
-type key() ::
    up
    | down
    | page_up
    | page_down
    | enter
    | tab
    | backspace
    | esc
    | stop
    | {char, char()}
    | {paste, binary()}.
-type action() ::
    {start, shikisha_fleet:opts()}
    | {send, id(), binary()}
    | {allow, id()}
    | {deny, id()}
    | {deny, id(), binary()}
    | {mode, id(), binary()}
    | {interrupt, id()}
    | {close, id()}
    | quit.
-type view() :: #{
    sessions := [shikisha_session:info()],
    log := [line()],
    free_mb := non_neg_integer() | undefined,
    now := integer()
}.
-type sgr() ::
    bold
    | dim
    | italic
    | underline
    | strike
    | reverse
    | red
    | green
    | yellow
    | blue
    | magenta
    | cyan.
-type span() :: {[sgr()], binary()}.
-type line() :: [span()].

-export_type([ui/0, key/0, action/0, view/0, sgr/0, span/0, line/0]).

%% Control characters, and the bidi controls that can reorder what is shown.
-define(UNSAFE,
    ~B"[\x00-\x1f\x7f\x{80}-\x{9f}\x{61c}\x{200e}\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}]"
).
-define(PAGE, 10).
-define(LINE_MAX, 2000).
-define(INPUT_MAX, 100000).
-define(PASTE_START, "\e[200~").
-define(PASTE_END, "\e[201~").
-define(HINTS,
    ~"n new · i message · a allow · d/D deny · m mode · c interrupt · x close · tab next · q detach"
).

-spec new(binary(), binary()) -> ui().
new(Cwd, Home) ->
    #{selected => undefined, mode => normal, scroll => 0, note => ~"", cwd => Cwd, home => Home}.

%% Returns the keys and what is left of a paste whose end has not been read
%% yet. The caller puts that in front of the next bytes it reads.
-spec keys(binary()) -> {[key()], binary()}.
keys(Typed) ->
    keys(Typed, []).

keys(<<?PASTE_START, Rest/binary>> = Typed, Keys) ->
    case binary:split(Rest, <<?PASTE_END>>) of
        [Pasted, After] -> keys(After, [{paste, pasted(Pasted)} | Keys]);
        [_Unfinished] -> {lists:reverse(Keys), Typed}
    end;
keys(<<"\e[A", Rest/binary>>, Keys) ->
    keys(Rest, [up | Keys]);
keys(<<"\e[B", Rest/binary>>, Keys) ->
    keys(Rest, [down | Keys]);
keys(<<"\e[5~", Rest/binary>>, Keys) ->
    keys(Rest, [page_up | Keys]);
keys(<<"\e[6~", Rest/binary>>, Keys) ->
    keys(Rest, [page_down | Keys]);
keys(<<"\e[", Rest/binary>>, Keys) ->
    keys(sequence(Rest), Keys);
keys(<<"\e\r", Rest/binary>>, Keys) ->
    keys(Rest, [{paste, ~"\n"} | Keys]);
keys(<<"\e", Rest/binary>>, Keys) ->
    keys(Rest, [esc | Keys]);
keys(<<"\r", Rest/binary>>, Keys) ->
    keys(Rest, [enter | Keys]);
keys(<<"\n", Rest/binary>>, Keys) ->
    keys(Rest, [enter | Keys]);
keys(<<"\t", Rest/binary>>, Keys) ->
    keys(Rest, [tab | Keys]);
keys(<<127, Rest/binary>>, Keys) ->
    keys(Rest, [backspace | Keys]);
keys(<<8, Rest/binary>>, Keys) ->
    keys(Rest, [backspace | Keys]);
keys(<<3, Rest/binary>>, Keys) ->
    keys(Rest, [stop | Keys]);
keys(<<Char/utf8, Rest/binary>>, Keys) when Char >= 32 -> keys(Rest, [{char, Char} | Keys]);
keys(<<_, Rest/binary>>, Keys) ->
    keys(Rest, Keys);
keys(<<>>, Keys) ->
    {lists:reverse(Keys), <<>>}.

%% A paste is text, never keys: line ends become \n and every other control
%% character is dropped, so nothing in it can act on a session.
pasted(Bytes) ->
    Lines = binary:replace(Bytes, [~"\r\n", ~"\r"], ~"\n", [global]),
    Spaced = binary:replace(Lines, ~"\t", ~" ", [global]),
    <<
        <<Char/utf8>>
     || <<Char/utf8>> <= valid(Spaced), Char >= 32 orelse Char =:= $\n, Char =/= 127
    >>.

valid(Bytes) ->
    case unicode:characters_to_binary(Bytes) of
        Bytes -> Bytes;
        _ -> <<>>
    end.

sequence(<<Final, Rest/binary>>) when Final >= 16#40, Final =< 16#7E -> Rest;
sequence(<<_, Rest/binary>>) -> sequence(Rest);
sequence(<<>>) -> <<>>.

-spec settle(ui(), [shikisha_session:info()]) -> ui().
settle(#{selected := Selected} = Ui, Sessions) ->
    Ids = [Id || #{id := Id} <- Sessions],
    case {lists:member(Selected, Ids), Ids} of
        {true, _} -> Ui;
        {false, [First | _]} -> Ui#{selected := First, scroll := 0};
        {false, []} -> Ui#{selected := undefined, scroll := 0}
    end.

-spec key(key(), ui(), [shikisha_session:info()]) -> {ui(), [action()]}.
key(Key, #{mode := normal} = Ui, Sessions) ->
    normal(Key, Ui#{note := ~""}, Sessions);
key(Key, #{mode := {input, Kind, Text}} = Ui, _Sessions) ->
    input(Key, Kind, Text, Ui).

normal(up, Ui, Sessions) ->
    {step(-1, Ui, Sessions), []};
normal(down, Ui, Sessions) ->
    {step(1, Ui, Sessions), []};
normal({char, $k}, Ui, Sessions) ->
    {step(-1, Ui, Sessions), []};
normal({char, $j}, Ui, Sessions) ->
    {step(1, Ui, Sessions), []};
normal(tab, Ui, Sessions) ->
    {waiting(Ui, Sessions), []};
normal(page_up, #{scroll := Scroll} = Ui, _Sessions) ->
    {Ui#{scroll := Scroll + ?PAGE}, []};
normal(page_down, #{scroll := Scroll} = Ui, _Sessions) ->
    {Ui#{scroll := most(0, Scroll - ?PAGE)}, []};
normal({char, $n}, Ui, _Sessions) ->
    {Ui#{mode := {input, directory, ~""}}, []};
normal({char, $q}, Ui, _Sessions) ->
    {Ui, [quit]};
normal(stop, Ui, _Sessions) ->
    {Ui, [quit]};
normal({paste, _Text}, Ui, _Sessions) ->
    {Ui#{note := ~"paste ignored, press i to write a message first"}, []};
normal(_Key, #{selected := undefined} = Ui, _Sessions) ->
    {Ui, []};
normal(enter, Ui, _Sessions) ->
    {Ui#{mode := {input, message, ~""}}, []};
normal({char, $i}, Ui, _Sessions) ->
    {Ui#{mode := {input, message, ~""}}, []};
normal({char, $a}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{allow, Id}]};
normal({char, $d}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{deny, Id}]};
normal({char, $D}, Ui, _Sessions) ->
    {Ui#{mode := {input, reason, ~""}}, []};
normal({char, $m}, #{selected := Id} = Ui, Sessions) ->
    {Ui, [{mode, Id, next(Mode)} || #{id := Other, mode := Mode} <- Sessions, Other =:= Id]};
normal({char, $c}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{interrupt, Id}]};
normal({char, $x}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{close, Id}]};
normal(_Key, Ui, _Sessions) ->
    {Ui, []}.

input({char, Char}, Kind, Text, Ui) ->
    {Ui#{mode := {input, Kind, <<Text/binary, Char/utf8>>}}, []};
input({paste, Pasted}, _Kind, Text, Ui) when byte_size(Text) + byte_size(Pasted) > ?INPUT_MAX ->
    {Ui#{note := ~"that paste is too long"}, []};
input({paste, Pasted}, directory, Text, Ui) ->
    Line = binary:replace(Pasted, ~"\n", <<>>, [global]),
    {Ui#{mode := {input, directory, <<Text/binary, Line/binary>>}}, []};
input({paste, Pasted}, Kind, Text, Ui) ->
    {Ui#{mode := {input, Kind, <<Text/binary, Pasted/binary>>}}, []};
input(tab, {prompt, Dir, Mode}, Text, Ui) ->
    {Ui#{mode := {input, {prompt, Dir, next(Mode)}, Text}}, []};
input(backspace, Kind, Text, Ui) ->
    Shorter = slice(Text, 0, most(0, string:length(Text) - 1)),
    {Ui#{mode := {input, Kind, Shorter}}, []};
input(enter, Kind, Text, Ui) ->
    submit(Kind, Text, Ui#{mode := normal});
input(Key, _Kind, _Text, Ui) when Key =:= esc; Key =:= stop ->
    {Ui#{mode := normal}, []};
input(_Key, _Kind, _Text, Ui) ->
    {Ui, []}.

submit(directory, Text, Ui) ->
    {Ui#{mode := {input, {prompt, directory(Text, Ui), ~""}, ~""}}, []};
submit({prompt, Dir, Mode}, Text, Ui) ->
    Opts = #{cwd => Dir, prompt => Text, mode => Mode},
    {Ui, [{start, #{Key => Value || Key := Value <- Opts, Value =/= ~""}}]};
submit(reason, ~"", #{selected := Id} = Ui) ->
    {Ui, [{deny, Id}]};
submit(reason, Text, #{selected := Id} = Ui) ->
    {Ui, [{deny, Id, Text}]};
submit(message, ~"", Ui) ->
    {Ui, []};
submit(message, Text, #{selected := Id} = Ui) ->
    {Ui#{scroll := 0}, [{send, Id, Text}]}.

%% An unknown mode and the two an operator cannot pick lead back to the start.
next(~"") -> ~"acceptEdits";
next(~"default") -> ~"acceptEdits";
next(~"acceptEdits") -> ~"auto";
next(~"auto") -> ~"plan";
next(_Mode) -> ~"default".

directory(~"", #{cwd := Cwd}) -> Cwd;
directory(~"~", #{home := Home}) -> Home;
directory(<<"~/", Rest/binary>>, #{home := Home}) -> filename:join(Home, Rest);
directory(Text, #{cwd := Cwd}) -> filename:absname(Text, Cwd).

step(Delta, #{selected := Selected} = Ui, Sessions) ->
    Ids = [Id || #{id := Id} <- Sessions],
    case position(Selected, Ids) of
        undefined ->
            Ui;
        Index ->
            Next = most(1, least(length(Ids), Index + Delta)),
            Ui#{selected := lists:nth(Next, Ids), scroll := 0}
    end.

waiting(#{selected := Selected} = Ui, Sessions) ->
    Waiting = [Id || #{id := Id, state := State} <- Sessions, waits(State)],
    case {[Id || Id <- Waiting, Id > Selected], Waiting} of
        {[Next | _], _} -> Ui#{selected := Next, scroll := 0};
        {[], [First | _]} -> Ui#{selected := First, scroll := 0};
        {[], []} -> Ui
    end.

waits(idle) -> true;
waits(awaiting_permission) -> true;
waits(_) -> false.

position(Wanted, Ids) ->
    case [Index || {Index, Id} <- lists:enumerate(Ids), Id =:= Wanted] of
        [Index] -> Index;
        [] -> undefined
    end.

%% True when a session started to need the operator between two views: it
%% stopped working, or it asks about another tool call.
-spec alert([shikisha_session:info()], [shikisha_session:info()]) -> boolean().
alert(Before, After) ->
    Was = #{Id => asks(Info) || #{id := Id} = Info <- Before},
    lists:any(
        fun(#{id := Id, state := State} = Info) ->
            State =/= working andalso is_map_key(Id, Was) andalso maps:get(Id, Was) =/= asks(Info)
        end,
        After
    ).

asks(#{state := State, pending := [#{id := Request} | _]}) -> {State, Request};
asks(#{state := State}) -> {State, none}.

-spec frame(ui(), view(), {pos_integer(), pos_integer()}) -> [line()].
frame(#{selected := Selected} = Ui, #{sessions := Sessions} = View, {Cols, Rows}) ->
    Room = most(1, Rows div 3),
    List = list(Selected, Sessions, Room, View),
    Body = most(0, Rows - length(List) - 4),
    Chosen = [Info || #{id := Id} = Info <- Sessions, Id =:= Selected],
    Lines =
        [header(View)] ++ List ++ [rule(Chosen, Cols)] ++
            body(Ui, View, Cols, Body) ++ [rule([], Cols), footer(Ui, Chosen, Cols)],
    [fit(Line, Cols) || Line <- lists:sublist(Lines, Rows)].

header(#{sessions := Sessions, free_mb := Free}) ->
    Waiting = length([State || #{state := State} <- Sessions, waits(State)]),
    Used = lists:sort([Usage || #{usage := Usage} <- Sessions, is_number(Usage)]),
    Parts =
        [
            ~" shikisha",
            format("~b sessions", [length(Sessions)]),
            format("~b waiting on you", [Waiting])
        ] ++
            [format("~.1f GB free", [Free / 1024]) || is_integer(Free)] ++
            [limit(lists:last(Used)) || Used =/= []],
    [{[bold], join(Parts, ~"  ·  ")}].

limit(Usage) when is_number(Usage) ->
    format("limit ~b%", [round(Usage * 100)]).

list(_Selected, [], _Room, _View) ->
    [[{[dim], ~"  no sessions yet, press n to start one"}]];
list(Selected, Sessions, Room, #{now := Now}) ->
    Ids = [Id || #{id := Id} <- Sessions],
    Skip =
        case position(Selected, Ids) of
            undefined -> 0;
            Index -> most(0, Index - Room)
        end,
    [row(Info, Selected, Now) || Info <- lists:sublist(Sessions, Skip + 1, Room)].

row(#{id := Id, state := State} = Info, Selected, Now) ->
    #{model := Model, cwd := Cwd, since := Since, turns := Turns, cost := Cost, title := Title} =
        Info,
    #{mode := Mode} = Info,
    Mark =
        case Id of
            Selected -> ~"▸";
            _ -> ~" "
        end,
    Text = format("~ts~3b  ~-10ts  ~-6ts  ~-12ts  ~-14ts  ~4ts  ~3bt  ~7ts  ~ts", [
        Mark,
        Id,
        label(State),
        string:slice(mode(Mode), 0, 6),
        string:slice(model(Model), 0, 12),
        string:slice(filename:basename(Cwd), 0, 14),
        age(Now - Since),
        Turns,
        format("$~.2f", [Cost * 1.0]),
        Title
    ]),
    [{[reverse || Id =:= Selected] ++ colour(State), Text}].

label(idle) -> ~"your turn";
label(working) -> ~"working";
label(awaiting_permission) -> ~"permission";
label(exited) -> ~"exited".

mode(~"default") -> ~"ask";
mode(~"acceptEdits") -> ~"edits";
mode(~"bypassPermissions") -> ~"bypass";
mode(Mode) -> Mode.

colour(idle) -> [green];
colour(working) -> [yellow];
colour(awaiting_permission) -> [bold, red];
colour(exited) -> [dim].

model(<<"claude-", Model/binary>>) -> Model;
model(Model) -> Model.

age(Seconds) when Seconds < 60 -> format("~bs", [most(0, Seconds)]);
age(Seconds) when Seconds < 3600 -> format("~bm", [Seconds div 60]);
age(Seconds) -> format("~bh", [Seconds div 3600]).

rule([#{id := Id, cwd := Cwd}], Cols) ->
    Label = format("── ~b · ~ts ", [Id, Cwd]),
    [{[dim], <<Label/binary, (dashes(Cols))/binary>>}];
rule([], Cols) ->
    [{[dim], dashes(Cols)}].

dashes(Cols) ->
    binary:copy(~"─", Cols).

body(#{scroll := Scroll}, #{log := Log}, Cols, Body) ->
    Rows = rows(lists:reverse(Log), most(1, Cols), Body + Scroll, []),
    Kept = lists:sublist(Rows, most(least(Body, length(Rows)), length(Rows) - Scroll)),
    Shown = lists:nthtail(most(0, length(Kept) - Body), Kept),
    Shown ++ lists:duplicate(Body - length(Shown), []).

rows([Line | Older], Cols, Need, Rows) when length(Rows) < Need ->
    {Head, _} = take(Line, ?LINE_MAX),
    rows(Older, Cols, Need, wrap(clean(Head), Cols) ++ Rows);
rows(_Log, _Cols, _Need, Rows) ->
    Rows.

wrap(Line, Cols) ->
    case take(Line, Cols) of
        {Row, []} -> [Row];
        {Row, Rest} -> [Row | wrap(Rest, Cols)]
    end.

take([{Style, Text} | Spans], Room) when Room > 0 ->
    Head = slice(Text, 0, Room),
    case Text of
        Head ->
            {Row, Rest} = take(Spans, Room - string:length(Head)),
            {[{Style, Head} | Row], Rest};
        <<Head:(byte_size(Head))/binary, Tail/binary>> ->
            {[{Style, Head}], [{Style, Tail} | Spans]}
    end;
take(Spans, _Room) ->
    {[], Spans}.

footer(#{mode := {input, Kind, Text}}, _Chosen, Cols) ->
    Label = prompt(Kind),
    Room = most(1, Cols - string:length(Label) - 1),
    Shown = binary:replace(Text, ~"\n", ~"↵", [global]),
    Tail = slice(Shown, most(0, string:length(Shown) - Room), infinity),
    [{[bold], <<Label/binary, Tail/binary, "▏"/utf8>>}];
footer(#{note := Note}, _Chosen, _Cols) when Note =/= ~"" ->
    [{[yellow], <<" ", Note/binary>>}];
footer(_Ui, [#{pending := [#{tool := Tool, summary := Summary, lines := 0} | _]}], _Cols) ->
    [{[bold, red], format(" a allow · d deny · ~ts ~ts", [Tool, Summary])}];
footer(_Ui, [#{pending := [#{tool := Tool, summary := Summary, lines := Lines} | _]}], _Cols) ->
    Text = format(" a allow · d deny · ~b more lines in the log · ~ts ~ts", [Lines, Tool, Summary]),
    [{[bold, red], Text}];
footer(_Ui, _Chosen, _Cols) ->
    [{[dim], <<" ", ?HINTS/binary>>}].

prompt(message) -> ~" message> ";
prompt(reason) -> ~" deny, tell it why (enter for no reason)> ";
prompt(directory) -> ~" directory (enter for here)> ";
prompt({prompt, _Dir, ~""}) -> ~" prompt (enter for none, tab picks a mode)> ";
prompt({prompt, _Dir, Mode}) -> format(" prompt (enter for none, tab mode: ~ts)> ", [mode(Mode)]).

-spec paint([line()]) -> iodata().
paint(Lines) ->
    paint(Lines, 1).

paint([Line | Lines], Row) ->
    Spans = [[[code(Sgr) || Sgr <- Style], Text, ~"\e[0m"] || {Style, Text} <- Line],
    [[format("\e[~b;1H", [Row]), Spans, ~"\e[K"] | paint(Lines, Row + 1)];
paint([], _Row) ->
    [].

code(bold) -> ~"\e[1m";
code(dim) -> ~"\e[2m";
code(italic) -> ~"\e[3m";
code(underline) -> ~"\e[4m";
code(strike) -> ~"\e[9m";
code(reverse) -> ~"\e[7m";
code(red) -> ~"\e[31m";
code(green) -> ~"\e[32m";
code(yellow) -> ~"\e[33m";
code(blue) -> ~"\e[34m";
code(magenta) -> ~"\e[35m";
code(cyan) -> ~"\e[36m".

-spec reason(term()) -> binary().
reason({at_capacity, Max}) ->
    format("refused: ~b sessions are already live", [Max]);
reason({low_memory, Free}) ->
    format("refused: only ~b MB of memory is free", [Free]);
reason({not_a_directory, Dir}) ->
    format("~ts is not a directory", [Dir]);
reason({not_found, Name}) ->
    format("~ts was not found on the PATH", [Name]);
reason(nothing_pending) ->
    ~"no permission request is waiting";
reason(idle) ->
    ~"nothing to interrupt";
reason(exited) ->
    ~"that session has exited";
reason(not_found) ->
    ~"that session is gone";
reason(invalid_mode) ->
    ~"that permission mode cannot be set from here";
reason(invalid_text) ->
    ~"that text is not valid UTF-8";
reason(Other) ->
    format("~0tp", [Other]).

fit(Line, Cols) ->
    {Row, _} = take(clean(Line), Cols),
    Row.

clean(Line) ->
    [{Style, plain(Text)} || {Style, Text} <- Line, Text =/= <<>>].

plain(Text) ->
    re:replace(Text, ?UNSAFE, ~" ", [global, unicode, {return, binary}]).

join([First | Parts], Separator) ->
    iolist_to_binary([First | [[Separator, Part] || Part <- Parts]]).

%% max/2 and min/2 are typed for any term; these keep an integer an integer.
-spec most(integer(), integer()) -> integer().
most(One, Other) when One >= Other -> One;
most(_One, Other) -> Other.

-spec least(integer(), integer()) -> integer().
least(One, Other) when One =< Other -> One;
least(_One, Other) -> Other.

-spec slice(binary(), non_neg_integer(), non_neg_integer() | infinity) -> binary().
slice(Text, Start, Length) ->
    case string:slice(Text, Start, Length) of
        Slice when is_binary(Slice) -> Slice
    end.

format(Format, Args) ->
    unicode:characters_to_binary(io_lib:format(Format, Args)).
