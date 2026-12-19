-module(shikisha_highlight_tests).

-include_lib("eunit/include/eunit.hrl").

plain_test() ->
    ?assertEqual(plain, shikisha_highlight:language(~"")),
    ?assertEqual(plain, shikisha_highlight:language(~"brainfuck")),
    ?assertEqual({[{[], ~"case X of"}], code}, shikisha_highlight:line(plain, ~"case X of", code)),
    ?assertEqual({[], code}, shikisha_highlight:line(plain, ~"", code)),
    ?assertEqual([], line(~"erlang", ~"")).

erlang_test() ->
    ?assertEqual(
        [
            {[], ~"f("},
            {[cyan], ~"X"},
            {[], ~") "},
            {[magenta], ~"when"},
            {[], ~" is_atom("},
            {[cyan], ~"X"},
            {[], ~") -> {ok, "},
            {[green], ~"\"a % b\\\"\""},
            {[], ~", "},
            {[yellow], ~"16#FF"},
            {[], ~", "},
            {[yellow], ~"1.5"},
            {[], ~"}. "},
            {[dim], ~"% case"}
        ],
        line(~"erlang", ~"f(X) when is_atom(X) -> {ok, \"a % b\\\"\", 16#FF, 1.5}. % case")
    ),
    ?assertEqual(
        [
            {[cyan], ~"?MODULE"},
            {[], ~":run("},
            {[yellow], ~"$\""},
            {[], ~", "},
            {[yellow], ~"$\\n"},
            {[], ~", x1)"}
        ],
        line(~"erl", ~"?MODULE:run($\", $\\n, x1)")
    ),
    ?assertEqual([{[], ~"begin_case end_of"}], line(~"erlang", ~"begin_case end_of")).

elixir_test() ->
    ?assertEqual(
        [
            {[magenta], ~"def"},
            {[], ~" run("},
            {[cyan], ~":ok"},
            {[], ~", a: "},
            {[yellow], ~"1"},
            {[], ~"), "},
            {[magenta], ~"do"},
            {[], ~": "},
            {[cyan], ~"Mod"},
            {[], ~".f("},
            {[cyan], ~"@attr"},
            {[], ~") "},
            {[dim], ~"# done"}
        ],
        line(~"elixir", ~"def run(:ok, a: 1), do: Mod.f(@attr) # done")
    ),
    ?assertEqual([{[], ~"a::b x#y"}], line(~"ex", ~"a::b x#y")).

shell_test() ->
    ?assertEqual(
        [
            {[magenta], ~"if"},
            {[], ~" [ -n "},
            {[green], ~"\"$HOME\""},
            {[], ~" ]; "},
            {[magenta], ~"then"},
            {[], ~" echo "},
            {[cyan], ~"$USER"},
            {[], ~" "},
            {[cyan], ~"${PATH}"},
            {[], ~" $# "},
            {[green], ~"'it''s'"},
            {[], ~"; "},
            {[magenta], ~"fi"},
            {[], ~" "},
            {[dim], ~"# end"}
        ],
        line(~"bash", ~"if [ -n \"$HOME\" ]; then echo $USER ${PATH} $# 'it''s'; fi # end")
    ),
    ?assertEqual([{[], ~"rebar3 ct --suite=x"}], line(~"sh", ~"rebar3 ct --suite=x")).

block_comment_test() ->
    Js = shikisha_highlight:language(~"js"),
    {One, State} = shikisha_highlight:line(Js, ~"let a = 1; /* note", code),
    ?assertEqual(
        [{[magenta], ~"let"}, {[], ~" a = "}, {[yellow], ~"1"}, {[], ~"; "}, {[dim], ~"/* note"}],
        One
    ),
    ?assertEqual({comment, ~"*/"}, State),
    ?assertEqual({[{[dim], ~"still"}], State}, shikisha_highlight:line(Js, ~"still", State)),
    ?assertEqual(
        {
            [{[dim], ~"end */"}, {[], ~" "}, {[magenta], ~"return"}, {[], ~" "}, {[green], ~"`x`"}],
            code
        },
        shikisha_highlight:line(Js, ~"end */ return `x`", State)
    ),
    ?assertEqual(
        [{[dim], ~"/* a */"}, {[], ~" b "}, {[dim], ~"// c"}], line(~"ts", ~"/* a */ b // c")
    ).

keys_test() ->
    ?assertEqual(
        [
            {[], ~"{"},
            {[cyan], ~"\"a\""},
            {[], ~": "},
            {[green], ~"\"b\""},
            {[], ~", "},
            {[cyan], ~"\"n\""},
            {[], ~" : "},
            {[magenta], ~"null"},
            {[], ~"}"}
        ],
        line(~"json", ~"{\"a\": \"b\", \"n\" : null}")
    ),
    ?assertEqual(
        [
            {[], ~"  - "},
            {[cyan], ~"name"},
            {[], ~": "},
            {[green], ~"\"x: y\""},
            {[], ~" "},
            {[dim], ~"# c"}
        ],
        line(~"yaml", ~"  - name: \"x: y\" # c")
    ),
    ?assertEqual([{[], ~"http://x.dev"}], line(~"yml", ~"http://x.dev")).

sql_test() ->
    ?assertEqual(
        [
            {[magenta], ~"SELECT"},
            {[], ~" id "},
            {[magenta], ~"from"},
            {[], ~" t "},
            {[magenta], ~"WHERE"},
            {[], ~" a = "},
            {[green], ~"'x'"},
            {[], ~" "},
            {[dim], ~"-- all"}
        ],
        line(~"sql", ~"SELECT id from t WHERE a = 'x' -- all")
    ).

diff_test() ->
    Styles = [
        Style
     || Text <- [~"--- a/x", ~"+++ b/x", ~"@@ -1 +1 @@", ~"-old", ~"+new", ~" same"],
        [{Style, _}] <- [line(~"diff", Text)]
    ],
    ?assertEqual([[bold], [bold], [cyan], [red], [green], []], Styles).

unterminated_test() ->
    ?assertEqual([{[], ~"x = "}, {[green], ~"\"open"}], line(~"python", ~"x = \"open")),
    Escaped = <<"a ", $", "b", $\\>>,
    ?assertEqual([{[], ~"a "}, {[green], <<$", "b", $\\>>}], line(~"python", Escaped)),
    ?assertEqual([{[], ~"${open"}], line(~"sh", ~"${open")),
    ?assertEqual(
        [{[], ~"é "}, {[magenta], ~"if"}, {[], ~" ñ1 日本"}], line(~"python", ~"é if ñ1 日本")
    ).

long_line_test() ->
    Long = binary:copy(~"if ", 1000),
    ?assertEqual([{[], Long}], line(~"python", Long)).

text_test() ->
    Sources = [
        {~"erlang", ~"f() -> $"},
        {~"erlang", <<$$, $\\>>},
        {~"js", ~"/* a */ /* b"},
        {~"rust", ~"fn f<'a>(x: &'a str) -> u8 { b'\\'' }"},
        {~"go", ~"s := `raw\\`"},
        {~"dockerfile", ~"FROM erlang:28 AS build"},
        {~"hcl", ~"resource \"x\" \"y\" { a = 1 } // c"},
        {~"toml", ~"key = \"v\" # c"},
        {~"lua", ~"local x = 1 -- c"},
        {~"ruby", ~"def f; :sym; @iv; end"},
        {~"c", ~"int main(void) { return 0; }"}
    ],
    _ = [
        ?assertEqual(Text, iolist_to_binary([Part || {_, Part} <- line(Name, Text)]))
     || {Name, Text} <- Sources
    ].

line(Name, Text) ->
    {Spans, _State} = shikisha_highlight:line(shikisha_highlight:language(Name), Text, code),
    Spans.
