-module(shikisha_proto).

-export([count/1, decode/1, valid/1, modes/0, user/1, allow/1, deny/2, interrupt/1, mode/2, full/1]).
-export([questions/2, answered/3]).
-export([
    asked/3, called/2, said/1, says/1, gave/2, gave/3, summary/1, noise/1, brief/1, cost/1, cut/2
]).

-type permission() :: #{
    id := binary(),
    tool := binary(),
    input := map(),
    summary := binary(),
    lines := non_neg_integer()
}.
%% A question of the CLI's `AskUserQuestion` tool, as a console shows it.
-type question() :: #{
    text := binary(),
    header := binary(),
    options := [option()],
    multi := boolean()
}.
-type option() :: #{label := binary(), about := binary()}.
-type result() :: #{
    ok := boolean(),
    cost := number(),
    turns := non_neg_integer(),
    queued := non_neg_integer(),
    reason := binary(),
    tokens => non_neg_integer(),
    quota => boolean()
}.
-type event() ::
    {init, binary(), binary(), binary()}
    | {mode, binary()}
    | {model, binary()}
    | {log, [shikisha_screen:entry()]}
    | {permission, permission(), [shikisha_screen:line()]}
    | {cancel, binary()}
    | {result, result()}
    | {usage, limit()}
    | {noise, binary()}
    | ignore.

%% How much of a window of the account's rate limit is used, from 0 to 1,
%% and when the window starts over, in seconds since the epoch.
-type limit() :: #{window := binary(), used := number(), resets := integer() | undefined}.

-export_type([event/0, permission/0, result/0, limit/0, question/0, option/0]).

-define(COST_MAX, 1.0e9).
-define(TOOL_COLS, 5).
-define(QUESTIONS_MAX, 4).
-define(OPTIONS_MAX, 8).
-define(QUESTION_BYTES, 2000).
-define(ANSWER_BYTES, 4000).
-define(WINDOW_BYTES, 64).
-define(MOMENT_MAX, (1 bsl 40)).
-define(SUMMARY_KEYS, [
    ~"command",
    ~"file_path",
    ~"filePath",
    ~"path",
    ~"pattern",
    ~"url",
    ~"query",
    ~"skill",
    ~"description",
    ~"prompt"
]).
-define(SUMMARY_MAX, 200).
-define(DETAIL_MAX, 200).
-define(DETAIL_WIDTH, 1000).
%% What one tool call gave back is kept to this many lines of this many bytes.
-define(GAVE_LINES, 200).
-define(GAVE_BYTES, 2000).
-define(GAVE_MAX, (1 bsl 20)).

-spec decode(binary()) -> event().
decode(Line) ->
    try json:decode(Line) of
        #{} = Json -> event(Json);
        _ -> {noise, Line}
    catch
        error:_ -> {noise, noise(Line)}
    end.

-spec valid(term()) -> boolean().
valid(Text) ->
    is_binary(Text) andalso unicode:characters_to_binary(Text) =:= Text.

%% The modes an operator may pick. `bypassPermissions` and `dontAsk` are left
%% out on purpose: nothing that comes over the socket can switch a session to
%% them.
-spec modes() -> [binary()].
modes() ->
    [~"default", ~"acceptEdits", ~"auto", ~"plan"].

-spec user(binary()) -> iodata().
user(Text) ->
    line(#{type => user, message => #{role => user, content => Text}}).

-spec allow(permission()) -> iodata().
allow(#{id := Id, input := Input}) ->
    answer(Id, #{behavior => allow, updatedInput => Input}).

-spec deny(permission(), binary()) -> iodata().
deny(#{id := Id}, Message) ->
    answer(Id, #{behavior => deny, message => Message}).

-spec interrupt(binary()) -> iodata().
interrupt(Id) ->
    line(#{type => control_request, request_id => Id, request => #{subtype => interrupt}}).

-spec mode(binary(), binary()) -> iodata().
mode(Id, Mode) ->
    line(#{
        type => control_request,
        request_id => Id,
        request => #{subtype => set_permission_mode, mode => Mode}
    }).

answer(Id, Response) ->
    line(#{
        type => control_response,
        response => #{subtype => success, request_id => Id, response => Response}
    }).

line(Json) ->
    [json:encode(Json), $\n].

event(#{~"type" := ~"system", ~"subtype" := ~"init", ~"session_id" := Session} = Json) ->
    Mode =
        case Json of
            #{~"permissionMode" := Reported} when is_binary(Reported) -> Reported;
            #{} -> ~""
        end,
    {init, Session, maps:get(~"model", Json, ~""), Mode};
event(#{~"type" := ~"system", ~"subtype" := ~"status", ~"permissionMode" := Mode}) when
    is_binary(Mode)
->
    {mode, Mode};
event(#{
    ~"type" := ~"control_response",
    ~"response" := #{~"subtype" := ~"success", ~"response" := #{~"mode" := Mode}}
}) when is_binary(Mode) ->
    {mode, Mode};
event(#{~"type" := Type, ~"message" := #{~"content" := Blocks}} = Json) when
    is_list(Blocks), Type =:= ~"assistant" orelse Type =:= ~"user"
->
    Indent = indent(maps:get(~"parent_tool_use_id", Json, null)),
    {log, [indented(Indent, Entry) || Block <- Blocks, Entry <- block(Block)]};
event(#{
    ~"type" := ~"control_request",
    ~"request_id" := Id,
    ~"request" := #{~"subtype" := ~"can_use_tool", ~"tool_name" := Tool} = Request
}) ->
    asked(Id, Tool, maps:get(~"input", Request, #{}));
event(#{~"type" := ~"control_cancel_request", ~"request_id" := Id}) ->
    {cancel, Id};
event(#{~"type" := ~"result"} = Json) ->
    {result, #{
        ok => maps:get(~"is_error", Json, false) =:= false,
        cost => cost(maps:get(~"total_cost_usd", Json, 0)),
        turns => number(maps:get(~"num_turns", Json, 0)),
        queued => number(maps:get(~"queued_turn_count", Json, 0)),
        reason => maps:get(~"subtype", Json, ~""),
        tokens => tokens(maps:get(~"usage", Json, #{}))
    }};
event(#{~"type" := ~"rate_limit_event", ~"rate_limit_info" := Info}) ->
    usage(Info);
event(#{}) ->
    ignore.

%% A request for permission, whatever the wire it came over: its id, the tool
%% and what the tool is given.
-spec asked(binary(), binary(), map()) -> event().
asked(Id, Tool, Input) ->
    Detail = detail(Input),
    Permission = #{
        id => Id, tool => Tool, input => Input, summary => summary(Input), lines => length(Detail)
    },
    {permission, Permission, Detail}.

%% The line of the log for a tool that is called. What it was called with
%% starts in one column for the tools with short names, to be read down.
-spec called(binary(), map()) -> shikisha_screen:line().
called(Tool, Input) ->
    Summary = summary(Input),
    Gap = binary:copy(~" ", gap(?TOOL_COLS - shikisha_width:width(Tool))),
    [{[tan], ~"▸ "}, {[bold, tan], binary:copy(Tool)}, {[dim], <<Gap/binary, Summary/binary>>}].

gap(Left) when Left > 0 -> Left + 1;
gap(_Left) -> 1.

%% What the agent says, marked `said` for the console to set it apart from
%% the tools around it; the text is as it was written.
-spec said(binary()) -> [shikisha_screen:entry()].
said(Text) ->
    [{said, Line} || Line <- shikisha_markdown:render(Text)].

usage(#{~"rateLimitType" := Window, ~"unifiedWindows" := Windows} = Info) when
    is_binary(Window), byte_size(Window) =< ?WINDOW_BYTES, is_map(Windows)
->
    case Windows of
        #{Window := #{~"utilization" := Used} = Shown} when is_number(Used), Used >= 0 ->
            At = maps:get(~"resetsAt", Shown, maps:get(~"resetsAt", Info, undefined)),
            {usage, #{window => binary:copy(Window), used => Used, resets => moment(At)}};
        #{} ->
            ignore
    end;
usage(_) ->
    ignore.

moment(At) when is_integer(At), At > 0, At < ?MOMENT_MAX -> At;
moment(_) -> undefined.

%% A line that is no JSON, as text that can be shown.
-spec noise(binary()) -> binary().
noise(Line) ->
    case unicode:characters_to_binary(Line) of
        Utf8 when is_binary(Utf8) -> Utf8;
        _ -> <<<<Byte/utf8>> || <<Byte>> <= Line>>
    end.

number(Value) when is_number(Value) -> Value;
number(_) -> 0.

%% The tokens a turn of `claude` took: what it read, from the cache or not,
%% and what it wrote.
tokens(#{} = Usage) ->
    count(
        lists:sum([
            count(maps:get(Key, Usage, 0))
         || Key <- [
                ~"input_tokens",
                ~"cache_creation_input_tokens",
                ~"cache_read_input_tokens",
                ~"output_tokens"
            ]
        ])
    );
tokens(_Usage) ->
    0.

%% A count of tokens an agent gives, or none where it is not one.
-spec count(term()) -> non_neg_integer().
count(Count) when is_integer(Count), Count >= 0, Count < 1 bsl 40 -> Count;
count(_) -> 0.

%% An amount of money that can be shown and added to. What a CLI says it
%% spent is its own word, and one outside any real range is no amount.
-spec cost(term()) -> number().
cost(Value) when is_number(Value), Value >= 0, Value < ?COST_MAX -> Value;
cost(_) -> 0.

indent(null) -> [];
indent(_) -> [{[dim], ~"  │ "}].

indented([], Entry) -> Entry;
indented(Indent, {detail, Line}) -> {detail, Indent ++ Line};
indented(Indent, {said, Line}) -> Indent ++ Line;
indented(Indent, Line) -> Indent ++ Line.

block(#{~"type" := ~"text", ~"text" := Text}) ->
    said(Text);
block(#{~"type" := ~"tool_use", ~"name" := Name} = Block) ->
    [called(Name, maps:get(~"input", Block, #{}))];
block(#{~"type" := ~"tool_result"} = Block) ->
    {Style, Mark} =
        case maps:get(~"is_error", Block, false) of
            true -> {[red], ~"  ⎿ error: "};
            _ -> {[dim], ~"  ⎿ "}
        end,
    Text = text(maps:get(~"content", Block, ~"")),
    [[{Style, iolist_to_binary([Mark, brief(Text)])}] | gave(Text, Style)];
block(_) ->
    [].

text(Text) when is_binary(Text) ->
    Text;
text(Parts) when is_list(Parts) ->
    iolist_to_binary([Text || #{~"type" := ~"text", ~"text" := Text} <- Parts]);
text(_) ->
    ~"".

%% What a tool call gave back, whole, as the lines a console shows when
%% details are: nothing when its first line already says all of it. At most
%% ?GAVE_LINES lines of ?GAVE_BYTES each, from its first ?GAVE_MAX bytes.
-spec gave(binary(), [shikisha_screen:sgr()]) -> [shikisha_screen:entry()].
gave(Text, Style) when byte_size(Text) > ?GAVE_MAX ->
    gave(cut(Text, ?GAVE_MAX), Style, true);
gave(Text, Style) ->
    gave(Text, Style, false).

%% The same, of a text that was cut, and says so when it was.
-spec gave(binary(), [shikisha_screen:sgr()], boolean()) -> [shikisha_screen:entry()].
gave(Text, Style, Cut) ->
    Lines =
        case trimmed(Text) of
            Only when byte_size(Only) =< ?SUMMARY_MAX ->
                case binary:match(Only, ~"\n") of
                    nomatch -> [];
                    _ -> walked(Only, Style, ?GAVE_LINES, [])
                end;
            Trimmed ->
                walked(Trimmed, Style, ?GAVE_LINES, [])
        end,
    Lines ++ [{detail, [{[dim], <<"    … the rest past 1 MB was not kept"/utf8>>}]} || Cut].

%% A line at a time, so that what is past the last line kept is only counted.
walked(Text, _Style, 0, Shown) ->
    Note =
        case count(Text, 0, 1) of
            1 -> ~"    … 1 more line";
            More -> iolist_to_binary([~"    … ", integer_to_binary(More), ~" more lines"])
        end,
    lists:reverse(Shown, [{detail, [{[dim], Note}]}]);
walked(Text, Style, Left, Shown) ->
    case binary:split(Text, ~"\n") of
        [Last] -> lists:reverse(Shown, [detail(Last, Style)]);
        [Line, Rest] -> walked(Rest, Style, Left - 1, [detail(Line, Style) | Shown])
    end.

%% The lines from `From` on, counted without taking them apart.
count(Text, From, Lines) ->
    case binary:match(Text, ~"\n", [{scope, {From, byte_size(Text) - From}}]) of
        {At, 1} -> count(Text, At + 1, Lines + 1);
        nomatch -> Lines
    end.

detail(Line, Style) ->
    {detail, [{Style, <<"    ", (bytes(Line, ?GAVE_BYTES))/binary>>}]}.

%% Without the line ends it ends with.
trimmed(<<>>) ->
    <<>>;
trimmed(Text) ->
    case binary:last(Text) of
        End when End =:= $\n; End =:= $\r -> trimmed(binary:part(Text, 0, byte_size(Text) - 1));
        _ -> Text
    end.

%% At most `Max` bytes of a line, copied out of the text it came from.
bytes(Text, Max) when byte_size(Text) =< Max ->
    binary:copy(Text);
bytes(Text, Max) ->
    <<(cut(Text, Max))/binary, "…"/utf8>>.

%% The first line of a text, cut where it gets long. A line end that ends
%% the text is no more to come.
-spec brief(binary()) -> binary().
brief(Text) ->
    case binary:split(Text, ~"\n") of
        [Only] -> short(Only);
        [First, <<>>] -> short(unreturned(First));
        [First, _More] -> <<(cut(slice(First), 4 * ?SUMMARY_MAX))/binary, "…"/utf8>>
    end.

unreturned(Line) ->
    case byte_size(Line) of
        Size when Size > 0 -> unreturned(Line, binary:part(Line, Size - 1, 1));
        _ -> Line
    end.

unreturned(Line, ~"\r") -> binary:part(Line, 0, byte_size(Line) - 1);
unreturned(Line, _Last) -> Line.

%% A line is cut at ?SUMMARY_MAX characters, and at four times as many bytes:
%% one character can be built of thousands of code points.
short(Text) ->
    case cut(slice(Text), 4 * ?SUMMARY_MAX) of
        Text -> Text;
        Cut -> <<Cut/binary, "…"/utf8>>
    end.

slice(Text) ->
    iolist_to_binary([string:slice(Text, 0, ?SUMMARY_MAX)]).

%% At most `Max` bytes of UTF-8, never a character cut in two, copied out of
%% whatever larger binary it came from.
-spec cut(binary(), non_neg_integer()) -> binary().
cut(Text, Max) when byte_size(Text) =< Max ->
    binary:copy(Text);
cut(Text, Max) ->
    case unicode:characters_to_binary(binary:part(Text, 0, Max)) of
        {incomplete, Valid, _} -> binary:copy(Valid);
        {error, Valid, _} -> binary:copy(Valid);
        Valid -> binary:copy(Valid)
    end.

%% Whether an input has a field the summary of a call is made of.
-spec says(map()) -> boolean().
says(Input) ->
    lists:any(fun(Key) -> is_binary(maps:get(Key, Input, undefined)) end, ?SUMMARY_KEYS).

%% What a call does, in the few words of a line of the log.
-spec summary(term()) -> binary().
summary(Input) ->
    {Summary, _Unseen} = summarise(Input),
    Summary.

summarise(Input) when is_map(Input) ->
    case [{Key, Value} || Key <- ?SUMMARY_KEYS, #{Key := Value} <- [Input], is_binary(Value)] of
        [{Key, Value} | _] -> unseen(brief(Value), Value, maps:remove(Key, Input), Input);
        [] -> unseen(short(encoded(Input)), encoded(Input), #{}, Input)
    end;
summarise(_) ->
    {~"", #{}}.

unseen(Whole, Whole, Rest, _Input) -> {Whole, Rest};
unseen(Summary, _Whole, _Rest, Input) -> {Summary, Input}.

encoded(Value) ->
    iolist_to_binary(json:encode(Value)).

%% Every field of a tool call, whole: what the operator reads before
%% answering a request whose detail the log cut short.
-spec full(map()) -> [shikisha_screen:line()].
full(Input) ->
    Ordered = lists:sort([{order(Key), Key, Value} || Key := Value <- Input, is_binary(Key)]),
    [[Span] || {_, Key, Value} <- Ordered, Span <- field(Key, Value)].

detail(Input) ->
    {_Summary, Unseen} = summarise(Input),
    Ordered = lists:sort([{order(Key), Key, Value} || Key := Value <- Unseen]),
    Fields = [Line || {_, Key, Value} <- Ordered, Line <- field(Key, Value)],
    {Head, Tail} = lists:split(min(?DETAIL_MAX, length(Fields)), Fields),
    {Shown, Over} = pieced(Head, ?DETAIL_MAX, [], 0),
    Lines = [[{[dim], ~"  │ "}, {Style, binary:copy(Piece)}] || {Style, Piece} <- Shown],
    case Over + length(Tail) of
        0 -> Lines;
        Hidden -> Lines ++ [[{[bold, red], hidden(Hidden)}]]
    end.

hidden(Count) ->
    iolist_to_binary([~"  │ … ", integer_to_binary(Count), ~" more lines not shown"]).

field(Key, Value) when is_binary(Value) ->
    case binary:split(Value, ~"\n", [global]) of
        [Only] ->
            [{change(Key), <<Key/binary, ": ", Only/binary>>}];
        Lines ->
            [{[], <<Key/binary, ":">>} | [{change(Key), <<"  ", Line/binary>>} || Line <- Lines]]
    end;
field(Key, Value) ->
    field(Key, encoded(Value)).

%% An edit reads as a diff: what goes first, then what comes instead.
order(~"old_string") -> 0;
order(~"new_string") -> 1;
order(_Key) -> 2.

%% What an edit removes is red and what it adds is green.
change(~"old_string") -> [red];
change(~"new_string") -> [green];
change(~"content") -> [green];
change(_Key) -> [].

%% The first `Left` pieces of the lines, and how many more there are. A line
%% past those is counted, not cut up.
pieced([{Style, Line} | Lines], Left, Shown, Over) when Left > 0 ->
    {Pieces, More} = pieces(Line, Left),
    Taken = lists:reverse([{Style, Piece} || Piece <- Pieces], Shown),
    pieced(Lines, Left - length(Pieces), Taken, Over + More);
pieced(Lines, _Left, Shown, Over) ->
    {lists:reverse(Shown), Over + lists:sum([counted(Line) || {_Style, Line} <- Lines])}.

pieces(Line, 0) ->
    {[], counted(Line)};
pieces(Line, Left) ->
    case string:slice(Line, 0, ?DETAIL_WIDTH) of
        Line ->
            {[Line], 0};
        <<Head/binary>> ->
            Rest = binary:part(Line, byte_size(Head), byte_size(Line) - byte_size(Head)),
            {Pieces, More} = pieces(Rest, Left - 1),
            {[Head | Pieces], More}
    end.

counted(Line) ->
    max(1, (string:length(Line) + ?DETAIL_WIDTH - 1) div ?DETAIL_WIDTH).

%% The questions of a request for `AskUserQuestion`, or `none` for any other
%% request and for questions a console cannot show: at most four of them, of
%% at most eight options each, all text, no question asked twice.
-spec questions(binary(), map()) -> [question()] | none.
questions(~"AskUserQuestion", #{~"questions" := Questions}) when
    is_list(Questions), Questions =/= [], length(Questions) =< ?QUESTIONS_MAX
->
    case asks(Questions) of
        none ->
            none;
        Read ->
            Texts = [Text || #{text := Text} <- Read],
            case length(lists:usort(Texts)) =:= length(Texts) of
                true -> Read;
                false -> none
            end
    end;
questions(_Tool, _Input) ->
    none.

asks([Question | Questions]) ->
    case {ask(Question), asks(Questions)} of
        {#{} = Read, [_ | _] = Rest} -> [Read | Rest];
        {#{} = Read, []} -> [Read];
        _ -> none
    end;
asks([]) ->
    [].

ask(#{~"question" := Text, ~"options" := Options} = Question) when
    is_list(Options), Options =/= [], length(Options) =< ?OPTIONS_MAX
->
    case {readable(Text), readable(maps:get(~"header", Question, ~"")), choices(Options)} of
        {{ok, Asked}, {ok, Header}, [_ | _] = Read} ->
            #{
                text => Asked,
                header => Header,
                options => Read,
                multi => maps:get(~"multiSelect", Question, false) =:= true
            };
        _ ->
            none
    end;
ask(_Question) ->
    none.

choices([#{~"label" := Label} = Option | Options]) ->
    case {readable(Label), readable(maps:get(~"description", Option, ~"")), choices(Options)} of
        {{ok, Text}, {ok, About}, Rest} when is_list(Rest) ->
            [#{label => Text, about => About} | Rest];
        _ ->
            none
    end;
choices([]) ->
    [];
choices(_Options) ->
    none.

readable(Text) when is_binary(Text), byte_size(Text) =< ?QUESTION_BYTES ->
    case valid(Text) of
        true -> {ok, Text};
        false -> error
    end;
readable(_Text) ->
    error.

%% The input of a request for `AskUserQuestion` with the operator's answers
%% in it: one answer to each question that was asked and to nothing else.
%% The rest of the input is left as the CLI sent it.
-spec answered(binary(), map(), term()) -> {ok, map()} | error.
answered(Tool, Input, Answers) when is_map(Answers) ->
    case questions(Tool, Input) of
        none ->
            error;
        Questions ->
            Asked = lists:sort([Text || #{text := Text} <- Questions]),
            Bad = [Answer || _ := Answer <- Answers, not answer(Answer)],
            case lists:sort(maps:keys(Answers)) =:= Asked andalso Bad =:= [] of
                true -> {ok, Input#{~"answers" => Answers}};
                false -> error
            end
    end;
answered(_Tool, _Input, _Answers) ->
    error.

answer(Answer) ->
    is_binary(Answer) andalso Answer =/= <<>> andalso byte_size(Answer) =< ?ANSWER_BYTES andalso
        valid(Answer).
