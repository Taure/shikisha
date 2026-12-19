-module(shikisha_highlight).

-export([language/1, line/3]).

-type span() :: shikisha_screen:span().
-type language() ::
    plain
    | diff
    | #{
        line := [binary()],
        block := {binary(), binary()} | none,
        quotes := [byte()],
        marks := [byte()],
        keywords := #{binary() => []},
        fold := boolean(),
        caps := boolean(),
        chars := boolean(),
        keys := none | quoted | bare
    }.
-type state() :: code | {comment, binary()}.

-export_type([language/0, state/0]).

-define(LINE_MAX, 2000).
-define(KEYWORD, [magenta]).
-define(STRING, [green]).
-define(COMMENT, [dim]).
-define(NUMBER, [yellow]).
-define(NAME, [cyan]).
-define(WORD(Char),
    ((Char >= $a andalso Char =< $z) orelse
        (Char >= $A andalso Char =< $Z) orelse
        (Char >= $0 andalso Char =< $9) orelse
        Char =:= $_ orelse Char >= 128)
).
-define(START(Char),
    ((Char >= $a andalso Char =< $z) orelse (Char >= $A andalso Char =< $Z) orelse Char =:= $_)
).

%% Takes the info string of a fenced code block, as in ```erlang.
-spec language(binary()) -> language().
language(Info) ->
    case string:lexemes(string:lowercase(Info), " \t,{}.") of
        [Name | _] -> named(Name);
        [] -> plain
    end.

%% Styles one line of code. The state carries a block comment over to the
%% next line; a string ends with its line.
-spec line(language(), binary(), state()) -> {[span()], state()}.
line(plain, Line, State) ->
    {span([], Line), State};
line(_Language, Line, State) when byte_size(Line) > ?LINE_MAX ->
    {span([], Line), State};
line(diff, Line, State) ->
    {span(diff(Line), Line), State};
line(Language, Line, {comment, Close}) ->
    case binary:split(Line, Close) of
        [Line] ->
            {span(?COMMENT, Line), {comment, Close}};
        [Before, After] ->
            scan(After, Language, $\s, [{?COMMENT, <<Before/binary, Close/binary>>}])
    end;
line(#{keys := bare} = Language, Line, code) ->
    case re:run(Line, ~B"^(\s*(?:- )*)([\w.\-/]+)(?=:(?:\s|$))", [{capture, [1, 2], binary}]) of
        {match, [Indent, Key]} when is_binary(Indent), is_binary(Key) ->
            Size = byte_size(Indent) + byte_size(Key),
            <<_:Size/binary, Rest/binary>> = Line,
            scan(Rest, Language, $\s, [{?NAME, Key}, {[], Indent}]);
        _ ->
            scan(Line, Language, $\s, [])
    end;
line(Language, Line, code) ->
    scan(Line, Language, $\s, []).

diff(<<"+++", _/binary>>) -> [bold];
diff(<<"---", _/binary>>) -> [bold];
diff(<<"@@", _/binary>>) -> ?NAME;
diff(<<"+", _/binary>>) -> [green];
diff(<<"-", _/binary>>) -> [red];
diff(_Line) -> [].

scan(<<>>, _Language, _Prev, Acc) ->
    {merge(lists:reverse(Acc)), code};
scan(Text, Language, Prev, Acc) ->
    case token(Text, Language, Prev) of
        {block, Open, Close} ->
            Size = byte_size(Open),
            <<_:Size/binary, Inside/binary>> = Text,
            case binary:split(Inside, Close) of
                [Inside] ->
                    {merge(lists:reverse([{?COMMENT, Text} | Acc])), {comment, Close}};
                [Comment, After] ->
                    Whole = <<Open/binary, Comment/binary, Close/binary>>,
                    scan(After, Language, $\s, [{?COMMENT, Whole} | Acc])
            end;
        {Style, Size} ->
            <<Token:Size/binary, Rest/binary>> = Text,
            scan(Rest, Language, binary:last(Token), [{Style, Token} | Acc])
    end.

token(Text, #{block := {Open, Close}} = Language, Prev) ->
    case starts(Text, Open) of
        true -> {block, Open, Close};
        false -> comment(Text, Language, Prev)
    end;
token(Text, Language, Prev) ->
    comment(Text, Language, Prev).

comment(Text, #{line := Prefixes} = Language, Prev) ->
    Loose = Prev =:= $\s orelse Prev =:= $\t,
    case [Prefix || Prefix <- Prefixes, starts(Text, Prefix), Loose orelse byte_size(Prefix) > 1] of
        [_ | _] -> {?COMMENT, byte_size(Text)};
        [] -> literal(Text, Language, Prev)
    end.

literal(<<$$, $\\, _/utf8, _/binary>> = Text, #{chars := true}, _Prev) ->
    <<_:2/binary, Char/utf8, _/binary>> = Text,
    {?NUMBER, 2 + byte_size(<<Char/utf8>>)};
literal(<<$$, Char/utf8, _/binary>>, #{chars := true}, _Prev) ->
    {?NUMBER, 1 + byte_size(<<Char/utf8>>)};
literal(<<Quote, Rest/binary>> = Text, #{quotes := Quotes, keys := Keys} = Language, Prev) ->
    case lists:member(Quote, Quotes) of
        true ->
            Size = 1 + quoted(Rest, Quote, 0),
            <<_:Size/binary, After/binary>> = Text,
            case Keys =/= none andalso string:trim(After, leading, " ") of
                <<":", _/binary>> -> {?NAME, Size};
                _ -> {?STRING, Size}
            end;
        false ->
            word(Text, Language, Prev)
    end.

quoted(<<$\\, _, Rest/binary>>, Quote, Size) -> quoted(Rest, Quote, Size + 2);
quoted(<<Quote, _/binary>>, Quote, Size) -> Size + 1;
quoted(<<_, Rest/binary>>, Quote, Size) -> quoted(Rest, Quote, Size + 1);
quoted(<<>>, _Quote, Size) -> Size.

word(<<Digit, _/binary>> = Text, _Language, Prev) when
    Digit >= $0, Digit =< $9, not ?WORD(Prev)
->
    {match, [{0, Size}]} = re:run(Text, ~B"^[0-9][0-9A-Za-z_#]*(\.[0-9][0-9A-Za-z_]*)?", [
        {capture, first}
    ]),
    {?NUMBER, Size};
word(<<Mark, ${, Rest/binary>> = Text, #{marks := Marks} = Language, Prev) when Mark =:= $$ ->
    case {lists:member(Mark, Marks), binary:match(Rest, ~"}")} of
        {true, {At, 1}} -> {?NAME, At + 3};
        _ -> name(Text, Language, Prev)
    end;
word(<<Mark, Next, Rest/binary>> = Text, #{marks := Marks} = Language, Prev) when
    ?START(Next), not ?WORD(Prev), Prev =/= Mark
->
    case lists:member(Mark, Marks) of
        true -> {?NAME, 2 + run(Rest, 0)};
        false -> name(Text, Language, Prev)
    end;
word(Text, Language, Prev) ->
    name(Text, Language, Prev).

name(<<First, Rest/binary>>, Language, Prev) when ?START(First), not ?WORD(Prev) ->
    #{keywords := Keywords, fold := Fold, caps := Caps} = Language,
    Size = 1 + run(Rest, 0),
    Word = <<First, (binary:part(Rest, 0, Size - 1))/binary>>,
    Known =
        case Fold of
            true -> string:lowercase(Word);
            false -> Word
        end,
    case Keywords of
        #{Known := _} -> {?KEYWORD, Size};
        #{} when Caps, First < $a -> {?NAME, Size};
        #{} -> {[], Size}
    end;
name(<<Char/utf8, _/binary>>, _Language, _Prev) ->
    {[], byte_size(<<Char/utf8>>)};
name(_Text, _Language, _Prev) ->
    {[], 1}.

run(<<Char, Rest/binary>>, Size) when ?WORD(Char), Char < 128 -> run(Rest, Size + 1);
run(_Text, Size) -> Size.

starts(Text, Prefix) ->
    Size = byte_size(Prefix),
    case Text of
        <<Prefix:Size/binary, _/binary>> -> true;
        _ -> false
    end.

merge([{Style, One}, {Style, Two} | Spans]) ->
    merge([{Style, <<One/binary, Two/binary>>} | Spans]);
merge([Span | Spans]) ->
    [Span | merge(Spans)];
merge([]) ->
    [].

span(_Style, <<>>) -> [];
span(Style, Text) -> [{Style, Text}].

named(Name) when Name =:= ~"diff"; Name =:= ~"patch" ->
    diff;
named(Name) when Name =:= ~"erlang"; Name =:= ~"erl" ->
    (base(
        ~"%",
        ~"""
    after and andalso band begin bnot bor bsl bsr bxor case catch cond div else end fun if
    let maybe not of or orelse receive rem try when xor
    """
    ))#{
        marks := "?", caps := true, chars := true
    };
named(Name) when Name =:= ~"elixir"; Name =:= ~"ex"; Name =:= ~"exs"; Name =:= ~"iex" ->
    (base(
        ~"#",
        ~"""
    after alias and case catch cond def defdelegate defexception defguard defimpl defmacro
    defmacrop defmodule defp defprotocol defstruct do else end false fn for if import in nil
    not or quote raise receive require rescue true try unless unquote use when with
    """
    ))#{
        marks := ":@", caps := true
    };
named(Name) when
    Name =:= ~"sh"; Name =:= ~"bash"; Name =:= ~"zsh"; Name =:= ~"shell"; Name =:= ~"console"
->
    (base(
        ~"#",
        ~"""
    case do done elif else esac exit export fi for function if in local return set then
    unset until while
    """
    ))#{
        marks := "$"
    };
named(Name) when Name =:= ~"python"; Name =:= ~"py" ->
    base(
        ~"#",
        ~"""
    False None True and as assert async await break class continue def del elif else except
    finally for from global if import in is lambda nonlocal not or pass raise return try
    while with yield
    """
    );
named(Name) when Name =:= ~"ruby"; Name =:= ~"rb" ->
    (base(
        ~"#",
        ~"""
    alias and begin break case class def do else elsif end ensure false for if in module
    next nil not or redo rescue retry return self super then true unless until when while
    yield
    """
    ))#{
        marks := ":@"
    };
named(Name) when
    Name =:= ~"javascript";
    Name =:= ~"js";
    Name =:= ~"jsx";
    Name =:= ~"typescript";
    Name =:= ~"ts";
    Name =:= ~"tsx"
->
    (slashes(
        ~"""
    as async await break case catch class const continue default delete do else enum export
    extends false finally for from function if implements import in instanceof interface
    let new null of return static super switch this throw true try type typeof undefined
    var void while yield
    """
    ))#{
        quotes := "\"'`"
    };
named(~"go") ->
    (slashes(
        ~"""
    break case chan const continue default defer else fallthrough false for func go goto if
    import interface map nil package range return select struct switch true type var
    """
    ))#{
        quotes := "\"`"
    };
named(Name) when Name =:= ~"rust"; Name =:= ~"rs" ->
    (slashes(
        ~"""
    as async await break const continue crate dyn else enum extern false fn for if impl in
    let loop match mod move mut pub ref return self static struct super trait true type
    unsafe use where while
    """
    ))#{
        quotes := "\""
    };
named(Name) when
    Name =:= ~"c";
    Name =:= ~"h";
    Name =:= ~"cpp";
    Name =:= ~"c++";
    Name =:= ~"java";
    Name =:= ~"kotlin";
    Name =:= ~"swift";
    Name =:= ~"csharp";
    Name =:= ~"cs"
->
    slashes(
        ~"""
    abstract bool boolean break case catch char class const continue default do double else
    enum extends extern false final finally float for fun func if implements import int
    interface long namespace new null nullptr override package private protected public
    return short signed sizeof static struct super switch template this throw true try
    typedef union unsigned using val var virtual void volatile while
    """
    );
named(~"lua") ->
    base(
        ~"--",
        ~"""
    and break do else elseif end false for function goto if in local nil not or repeat
    return then true until while
    """
    );
named(~"sql") ->
    (base(
        ~"--",
        ~"""
    add all alter and as asc begin between by case column commit constraint create
    default delete desc distinct drop else end exists foreign from group having in index
    inner insert into is join key left limit not null offset on or order outer primary
    references returning right rollback select set table then union unique update values
    when where with
    """
    ))#{
        block := {~"/*", ~"*/"}, quotes := "'", fold := true
    };
named(Name) when Name =:= ~"json"; Name =:= ~"jsonc"; Name =:= ~"json5" ->
    (slashes(~"false null true"))#{quotes := "\"", keys := quoted};
named(Name) when Name =:= ~"yaml"; Name =:= ~"yml" ->
    (base(~"#", ~"false no null true yes"))#{keys := bare};
named(Name) when Name =:= ~"toml"; Name =:= ~"ini" ->
    base(~"#", ~"false true");
named(Name) when Name =:= ~"hcl"; Name =:= ~"terraform"; Name =:= ~"tf" ->
    (base(
        ~"#",
        ~"""
    data false for in locals module null output provider resource terraform true variable
    """
    ))#{
        line := [~"#", ~"//"], quotes := "\""
    };
named(Name) when Name =:= ~"dockerfile"; Name =:= ~"docker" ->
    (base(
        ~"#",
        ~"""
    add arg cmd copy entrypoint env expose from healthcheck label run shell user volume
    workdir
    """
    ))#{
        fold := true, marks := "$"
    };
named(_Name) ->
    plain.

slashes(Keywords) ->
    (base(~"//", Keywords))#{block := {~"/*", ~"*/"}}.

base(Comment, Keywords) ->
    #{
        line => [Comment],
        block => none,
        quotes => "\"'",
        marks => [],
        keywords => #{Word => [] || Word <- string:lexemes(Keywords, " \n")},
        fold => false,
        caps => false,
        chars => false,
        keys => none
    }.
