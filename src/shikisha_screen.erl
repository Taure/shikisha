-module(shikisha_screen).

-export([new/2, keys/1, settle/2, seek/3, key/3, alert/2, frame/3, paint/1, reason/1]).

-type id() :: shikisha_session:id().
-type kind() :: message | reason | directory | search | {prompt, binary(), binary()}.
-type mode() :: normal | help | {view, non_neg_integer()} | {input, kind(), binary()}.
%% A search of the log. `at` counts matching lines from the newest one. `seek/3`
%% fills in how many there are and which log line `at` is, and scrolls to it
%% when `jump` is set.
-type find() :: #{
    text := binary(),
    at := pos_integer(),
    count := non_neg_integer(),
    line := non_neg_integer() | undefined,
    jump := boolean()
}.
-type ui() :: #{
    selected := id() | undefined,
    mode := mode(),
    scroll := non_neg_integer(),
    note := binary(),
    cwd := binary(),
    home := binary(),
    bell := boolean(),
    find := find() | none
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
    ~"n new · i message · a allow · d/D deny · m mode · c interrupt · x close · tab next · ? keys · q detach"
).
-define(KEYS, [
    {~"up down j k", ~"select a session"},
    {~"tab", ~"jump to the next session that waits on you"},
    {~"n", ~"new session: directory, then a first prompt; tab picks its mode"},
    {~"i enter", ~"write a message; alt+enter adds a line"},
    {~"a  d", ~"allow or deny the oldest permission request"},
    {~"D", ~"deny and tell the session why"},
    {~"v", ~"read the whole request before you answer"},
    {~"m", ~"switch the permission mode: ask, edits, auto, plan"},
    {~"c", ~"interrupt the running turn"},
    {~"x", ~"close the session and stop its claude"},
    {~"pgup pgdn", ~"scroll the log"},
    {~"/", ~"search the log; [ older match, ] newer, esc clears"},
    {~"b", ~"bell on or off"},
    {~"q", ~"detach; the sessions keep running"},
    {~"?", ~"this list"}
]).

-spec new(binary(), binary()) -> ui().
new(Cwd, Home) ->
    #{
        selected => undefined,
        mode => normal,
        scroll => 0,
        note => ~"",
        cwd => Cwd,
        home => Home,
        bell => true,
        find => none
    }.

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
        {true, _} -> viewing(Ui, Sessions);
        {false, [First | _]} -> viewing(chosen(First, Ui), Sessions);
        {false, []} -> viewing(chosen(undefined, Ui), Sessions)
    end.

%% A request that was answered or withdrawn while it was read closes its view.
viewing(#{mode := {view, _}} = Ui, Sessions) ->
    case pending(Ui, Sessions) of
        [] -> Ui#{mode := normal};
        [_] -> Ui
    end;
viewing(Ui, _Sessions) ->
    Ui.

%% Another session is another log: a search starts over at its newest match.
chosen(Id, #{find := Find} = Ui) ->
    Ui#{selected := Id, scroll := 0, find := again(Find)}.

again(none) -> none;
again(Find) -> Find#{at := 1, jump := true}.

pending(#{selected := Selected}, Sessions) ->
    [Request || #{id := Id, pending := [Request | _]} <- Sessions, Id =:= Selected].

%% What only the frame's size and the log can settle, before a frame is drawn:
%% where a search stands and how far a request can be scrolled.
-spec seek(ui(), view(), {pos_integer(), pos_integer()}) -> ui().
seek(#{mode := {view, Scroll}} = Ui, #{sessions := Sessions}, {Cols, Rows}) ->
    {_Room, Body} = layout(Sessions, Rows),
    Have = length(top(request(Ui, Sessions), most(2, Cols), Scroll + Body, [])),
    Ui#{mode := {view, least(Scroll, most(0, Have - Body))}};
seek(#{find := #{text := Text, at := At, jump := Jump} = Find} = Ui, View, {Cols, Rows}) ->
    #{sessions := Sessions, log := Log} = View,
    Newest = lists:reverse(Log),
    case hits(Newest, pattern(Text), 0) of
        [] ->
            Ui#{find := Find#{at := 1, count := 0, line := undefined, jump := false}};
        Hits ->
            Now = most(1, least(length(Hits), At)),
            Line = nth(Now, Hits),
            Found = Ui#{
                find := Find#{at := Now, count := length(Hits), line := Line, jump := false}
            },
            {_Room, Body} = layout(Sessions, Rows),
            jump(Jump, below(lists:sublist(Newest, Line), most(2, Cols), 0), Body, Found)
    end;
seek(Ui, _View, _Size) ->
    Ui.

%% Puts the match in the middle of the log, counted in rows from the bottom.
jump(true, Below, Body, Ui) -> Ui#{scroll := most(0, Below - Body div 2)};
jump(false, _Below, _Body, Ui) -> Ui.

%% lists:nth/2 is typed for any term; this keeps an index an integer.
-spec nth(pos_integer(), [non_neg_integer()]) -> non_neg_integer().
nth(1, [Hit | _]) -> Hit;
nth(Nth, [_ | Hits]) -> nth(Nth - 1, Hits).

hits([Line | Older], Pattern, Index) ->
    case hit(shown(Line), Pattern) of
        true -> [Index | hits(Older, Pattern, Index + 1)];
        false -> hits(Older, Pattern, Index + 1)
    end;
hits([], _Pattern, _Index) ->
    [].

hit(Line, Pattern) ->
    re:run(text(Line), Pattern, [{capture, none}]) =:= match.

below([Line | Lines], Cols, Rows) ->
    below(Lines, Cols, Rows + length(wrap(shown(Line), Cols)));
below([], _Cols, Rows) ->
    Rows.

%% The text as typed, matched without regard to case: everything that could
%% mean something in a pattern is escaped.
pattern(Text) ->
    Quoted = re:replace(Text, ~B"[^A-Za-z0-9 ]", ~B"\\&", [global, unicode, {return, binary}]),
    {ok, Pattern} = re:compile(Quoted, [caseless, unicode]),
    Pattern.

-spec key(key(), ui(), [shikisha_session:info()]) -> {ui(), [action()]}.
key(Key, #{mode := normal} = Ui, Sessions) ->
    normal(Key, Ui#{note := ~""}, Sessions);
key(_Key, #{mode := help} = Ui, _Sessions) ->
    {Ui#{mode := normal}, []};
key(Key, #{mode := {view, Scroll}} = Ui, _Sessions) ->
    view(Key, Scroll, Ui#{note := ~""});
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
normal({char, $?}, Ui, _Sessions) ->
    {Ui#{mode := help}, []};
normal({char, $b}, #{bell := true} = Ui, _Sessions) ->
    {Ui#{bell := false, note := ~"bell off"}, []};
normal({char, $b}, #{bell := false} = Ui, _Sessions) ->
    {Ui#{bell := true, note := ~"bell on"}, []};
normal(esc, Ui, _Sessions) ->
    {Ui#{find := none}, []};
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
normal({char, $v}, Ui, Sessions) ->
    case pending(Ui, Sessions) of
        [_] -> {Ui#{mode := {view, 0}}, []};
        [] -> {Ui#{note := reason(nothing_pending)}, []}
    end;
normal({char, $m}, #{selected := Id} = Ui, Sessions) ->
    {Ui, [{mode, Id, next(Mode)} || #{id := Other, mode := Mode} <- Sessions, Other =:= Id]};
normal({char, $c}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{interrupt, Id}]};
normal({char, $x}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{close, Id}]};
normal({char, $/}, Ui, _Sessions) ->
    {Ui#{mode := {input, search, ~""}}, []};
normal({char, $[}, Ui, _Sessions) ->
    {match(1, Ui), []};
normal({char, $]}, Ui, _Sessions) ->
    {match(-1, Ui), []};
normal(_Key, Ui, _Sessions) ->
    {Ui, []}.

match(_Step, #{find := none} = Ui) ->
    Ui#{note := ~"nothing is searched for, press / first"};
match(Step, #{find := #{at := At} = Find} = Ui) ->
    Ui#{find := Find#{at := most(1, At + Step), jump := true}}.

%% The whole of a permission request. It is answered from here as well, so
%% reading it to the end is not a detour.
view(Key, Scroll, Ui) when Key =:= up; Key =:= {char, $k} ->
    {Ui#{mode := {view, most(0, Scroll - 1)}}, []};
view(Key, Scroll, Ui) when Key =:= down; Key =:= {char, $j} ->
    {Ui#{mode := {view, Scroll + 1}}, []};
view(page_up, Scroll, Ui) ->
    {Ui#{mode := {view, most(0, Scroll - ?PAGE)}}, []};
view(page_down, Scroll, Ui) ->
    {Ui#{mode := {view, Scroll + ?PAGE}}, []};
view({char, $a}, _Scroll, #{selected := Id} = Ui) when is_integer(Id) ->
    {Ui#{mode := normal}, [{allow, Id}]};
view({char, $d}, _Scroll, #{selected := Id} = Ui) when is_integer(Id) ->
    {Ui#{mode := normal}, [{deny, Id}]};
view({char, $D}, _Scroll, Ui) ->
    {Ui#{mode := {input, reason, ~""}}, []};
view(Key, _Scroll, Ui) when
    Key =:= esc; Key =:= stop; Key =:= enter; Key =:= {char, $v}; Key =:= {char, $q}
->
    {Ui#{mode := normal}, []};
view(_Key, _Scroll, Ui) ->
    {Ui, []}.

input({char, Char}, Kind, Text, Ui) ->
    {Ui#{mode := {input, Kind, <<Text/binary, Char/utf8>>}}, []};
input({paste, Pasted}, _Kind, Text, Ui) when byte_size(Text) + byte_size(Pasted) > ?INPUT_MAX ->
    {Ui#{note := ~"that paste is too long"}, []};
input({paste, Pasted}, Kind, Text, Ui) when Kind =:= directory; Kind =:= search ->
    Line = binary:replace(Pasted, ~"\n", <<>>, [global]),
    {Ui#{mode := {input, Kind, <<Text/binary, Line/binary>>}}, []};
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
submit(search, ~"", Ui) ->
    {Ui#{find := none}, []};
submit(search, Text, Ui) ->
    Find = #{text => Text, at => 1, count => 0, line => undefined, jump => true},
    {Ui#{find := Find}, []};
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
            chosen(lists:nth(Next, Ids), Ui)
    end.

waiting(#{selected := Selected} = Ui, Sessions) ->
    Waiting = [Id || #{id := Id, state := State} <- Sessions, waits(State)],
    case {[Id || Id <- Waiting, Id > Selected], Waiting} of
        {[Next | _], _} -> chosen(Next, Ui);
        {[], [First | _]} -> chosen(First, Ui);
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
    {Room, Body} = layout(Sessions, Rows),
    Chosen = [Info || #{id := Id} = Info <- Sessions, Id =:= Selected],
    Lines =
        [header(Ui, View)] ++ list(Selected, Sessions, Room, View) ++ [rule(Ui, Chosen, Cols)] ++
            body(Ui, View, Cols, Body) ++ [rule(Cols), footer(Ui, Chosen, Cols)],
    [fit(Line, Cols) || Line <- lists:sublist(Lines, Rows)].

%% How many rows the session list may take, and how many are left for the body
%% between the two rules.
layout(Sessions, Rows) ->
    Room = most(1, Rows div 3),
    Listed = most(1, least(Room, length(Sessions))),
    {Room, most(0, Rows - Listed - 4)}.

header(#{bell := Bell}, #{sessions := Sessions, free_mb := Free}) ->
    Waiting = length([State || #{state := State} <- Sessions, waits(State)]),
    Used = lists:sort([Usage || #{usage := Usage} <- Sessions, is_number(Usage)]),
    Parts =
        [
            ~" shikisha",
            format("~b sessions", [length(Sessions)]),
            format("~b waiting on you", [Waiting])
        ] ++
            [format("~.1f GB free", [Free / 1024]) || is_integer(Free)] ++
            [limit(lists:last(Used)) || Used =/= []] ++
            [~"bell off" || not Bell],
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
    Text = format("~ts~3b  ~ts  ~ts  ~ts  ~ts  ~4ts  ~3bt  ~7ts  ~ts", [
        Mark,
        Id,
        shikisha_width:pad(label(State), 10),
        shikisha_width:pad(mode(Mode), 6),
        shikisha_width:pad(model(Model), 12),
        shikisha_width:pad(base(Cwd), 14),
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

base(Cwd) ->
    case filename:basename(Cwd) of
        Base when is_binary(Base) -> Base
    end.

model(<<"claude-", Model/binary>>) -> Model;
model(Model) -> Model.

age(Seconds) when Seconds < 60 -> format("~bs", [most(0, Seconds)]);
age(Seconds) when Seconds < 3600 -> format("~bm", [Seconds div 60]);
age(Seconds) -> format("~bh", [Seconds div 3600]).

rule(#{mode := help}, _Chosen, Cols) ->
    titled(~"── keys ", Cols);
rule(#{mode := {view, _}}, [#{id := Id, pending := [#{tool := Tool, input := Input} | _]}], Cols) ->
    Label = format("── ~b · ~ts request · ~b lines ", [Id, Tool, length(shikisha_proto:full(Input))]),
    titled(Label, Cols);
rule(#{find := #{text := Text, at := At, count := Count}}, [#{id := Id, cwd := Cwd}], Cols) ->
    titled(format("── ~b · ~ts · search ~ts: ~ts ", [Id, Cwd, Text, matches(At, Count)]), Cols);
rule(_Ui, [#{id := Id, cwd := Cwd}], Cols) ->
    titled(format("── ~b · ~ts ", [Id, Cwd]), Cols);
rule(_Ui, [], Cols) ->
    rule(Cols).

rule(Cols) ->
    [{[dim], dashes(Cols)}].

titled(Label, Cols) ->
    [{[dim], <<Label/binary, (dashes(Cols))/binary>>}].

matches(_At, 0) -> ~"no match";
matches(At, Count) -> format("~b of ~b, [ older ] newer, esc clears", [At, Count]).

dashes(Cols) ->
    binary:copy(~"─", Cols).

body(#{mode := help}, _View, _Cols, Body) ->
    Keys = [
        [{[bold], shikisha_width:pad(<<"  ", Key/binary>>, 16)}, {[], Text}]
     || {Key, Text} <- ?KEYS
    ],
    filled(lists:sublist(Keys, Body), Body);
body(#{mode := {view, Scroll}} = Ui, #{sessions := Sessions}, Cols, Body) ->
    Rows = top(request(Ui, Sessions), most(2, Cols), Scroll + Body, []),
    filled(lists:nthtail(least(Scroll, length(Rows)), Rows), Body);
body(#{scroll := Scroll} = Ui, #{log := Log}, Cols, Body) ->
    Rows = rows(lists:reverse(Log), most(2, Cols), Body + Scroll, marker(Ui), 0, []),
    Kept = lists:sublist(Rows, most(least(Body, length(Rows)), length(Rows) - Scroll)),
    filled(lists:nthtail(most(0, length(Kept) - Body), Kept), Body).

filled(Shown, Body) ->
    Shown ++ lists:duplicate(Body - length(Shown), []).

request(Ui, Sessions) ->
    case pending(Ui, Sessions) of
        [#{input := Input}] -> shikisha_proto:full(Input);
        [] -> []
    end.

%% The first `Need` rows of lines that are read from the top.
top([Line | Lines], Cols, Need, Rows) when length(Rows) < Need ->
    top(Lines, Cols, Need, lists:reverse(wrap(clean(Line), Cols), Rows));
top(_Lines, _Cols, Need, Rows) ->
    lists:sublist(lists:reverse(Rows), Need).

%% The last `Need` rows of the log, whose newest line comes first here.
rows([Line | Older], Cols, Need, Marker, Index, Rows) when length(Rows) < Need ->
    Marked = marked(shown(Line), Index, Marker),
    rows(Older, Cols, Need, Marker, Index + 1, wrap(Marked, Cols) ++ Rows);
rows(_Log, _Cols, _Need, _Marker, _Index, Rows) ->
    Rows.

shown(Line) ->
    {Head, _} = take(Line, ?LINE_MAX),
    clean(Head).

marker(#{find := #{text := Text, line := Line}}) -> {pattern(Text), Line};
marker(#{find := none}) -> none.

marked(Line, _Index, none) -> Line;
marked(Line, Index, {Pattern, Index}) -> mark(Line, Pattern, [reverse, bold, yellow]);
marked(Line, _Index, {Pattern, _Current}) -> mark(Line, Pattern, [reverse]).

%% Styles what the pattern matches. A match may run across spans, so it is
%% found in the text of the whole line and the spans are cut where it starts
%% and ends.
mark(Line, Pattern, Style) ->
    case re:run(text(Line), Pattern, [global, {capture, first, index}]) of
        {match, Found} -> shade(Line, [Range || [Range] <- Found], 0, Style);
        _ -> Line
    end.

shade(Spans, [], _At, _Style) ->
    Spans;
shade([], _Ranges, _At, _Style) ->
    [];
shade([{_Sgr, <<>>} | Spans], Ranges, At, Style) ->
    shade(Spans, Ranges, At, Style);
shade([{Sgr, Text} | Spans], [{Start, _} | _] = Ranges, At, Style) when
    Start >= At + byte_size(Text)
->
    [{Sgr, Text} | shade(Spans, Ranges, At + byte_size(Text), Style)];
shade([{Sgr, Text} | Spans], [{Start, _} | _] = Ranges, At, Style) when Start > At ->
    <<Head:(Start - At)/binary, Rest/binary>> = Text,
    [{Sgr, Head} | shade([{Sgr, Rest} | Spans], Ranges, Start, Style)];
shade([{Sgr, Text} | Spans], [{Start, Length} | Later] = Ranges, At, Style) ->
    Bytes = least(byte_size(Text), Start + Length - At),
    <<Head:Bytes/binary, Rest/binary>> = Text,
    Left =
        case At + Bytes >= Start + Length of
            true -> Later;
            false -> Ranges
        end,
    [{Style ++ (Sgr -- Style), Head} | shade([{Sgr, Rest} | Spans], Left, At + Bytes, Style)].

wrap(Line, Cols) ->
    case take(Line, Cols) of
        {Row, []} -> [Row];
        {Row, Rest} -> [Row | wrap(Rest, Cols)]
    end.

%% Room is counted in terminal columns, so a wide character takes two.
take([{Style, Text} | Spans], Room) when Room > 0 ->
    case shikisha_width:cut(Text, Room) of
        {Text, <<>>, Used} ->
            {Row, Rest} = take(Spans, Room - Used),
            {[{Style, Text} | Row], Rest};
        {<<>>, _Tail, _Used} ->
            {[], [{Style, Text} | Spans]};
        {Head, Tail, _Used} ->
            {[{Style, Head}], [{Style, Tail} | Spans]}
    end;
take(Spans, _Room) ->
    {[], Spans}.

footer(#{mode := {input, Kind, Text}}, _Chosen, Cols) ->
    Label = prompt(Kind),
    Room = most(1, Cols - shikisha_width:width(Label) - 1),
    Shown = binary:replace(Text, ~"\n", ~"↵", [global]),
    Tail = shikisha_width:tail(Shown, Room),
    [{[bold], <<Label/binary, Tail/binary, "▏"/utf8>>}];
footer(#{mode := help}, _Chosen, _Cols) ->
    [{[dim], ~" any key closes this"}];
footer(#{mode := {view, _}}, _Chosen, _Cols) ->
    [
        {
            [bold, red],
            ~" a allow · d deny · D deny and say why · up down pgup pgdn scroll · esc back"
        }
    ];
footer(#{note := Note}, _Chosen, _Cols) when Note =/= ~"" ->
    [{[yellow], <<" ", Note/binary>>}];
footer(_Ui, [#{pending := [#{tool := Tool, summary := Summary, lines := 0} | _]}], _Cols) ->
    [{[bold, red], format(" a allow · d deny · ~ts ~ts", [Tool, Summary])}];
footer(_Ui, [#{pending := [#{tool := Tool, summary := Summary} | _]}], _Cols) ->
    [{[bold, red], format(" a allow · d deny · v reads all of it · ~ts ~ts", [Tool, Summary])}];
footer(_Ui, _Chosen, _Cols) ->
    [{[dim], <<" ", ?HINTS/binary>>}].

prompt(message) -> ~" message> ";
prompt(reason) -> ~" deny, tell it why (enter for no reason)> ";
prompt(directory) -> ~" directory (enter for here)> ";
prompt(search) -> ~" search the log (enter for none)> ";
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

text(Line) ->
    iolist_to_binary([Text || {_, Text} <- Line]).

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
