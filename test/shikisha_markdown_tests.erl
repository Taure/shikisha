-module(shikisha_markdown_tests).

-include_lib("eunit/include/eunit.hrl").

plain_test() ->
    ?assertEqual([[{[], ~"one"}], [], [{[], ~"  two"}]], render(~"one\n\n  two")),
    ?assertEqual([[]], render(~"")).

emphasis_test() ->
    ?assertEqual([{[], ~"a "}, {[bold], ~"b"}, {[], ~" c"}], line(~"a **b** c")),
    ?assertEqual([{[], ~"a "}, {[bold], ~"b"}, {[], ~" c"}], line(~"a __b__ c")),
    ?assertEqual([{[], ~"a "}, {[italic], ~"b"}, {[], ~" c"}], line(~"a *b* c")),
    ?assertEqual([{[], ~"a "}, {[italic], ~"b"}, {[], ~" c"}], line(~"a _b_ c")),
    ?assertEqual([{[bold, italic], ~"b"}], line(~"***b***")),
    ?assertEqual([{[strike], ~"gone"}], line(~"~~gone~~")),
    ?assertEqual([{[bold], ~"Note:"}, {[], ~" text"}], line(~"**Note:** text")),
    ?assertEqual([{[bold], ~"太字"}, {[], ~"です"}], line(~"**太字**です")).

nested_test() ->
    ?assertEqual(
        [{[bold], ~"a "}, {[bold, italic], ~"b"}, {[bold], ~" c"}], line(~"**a *b* c**")
    ),
    ?assertEqual(
        [{[italic], ~"a "}, {[bold, italic], ~"b"}, {[italic], ~" c"}], line(~"*a **b** c*")
    ),
    ?assertEqual([{[bold, cyan], ~"a_b"}], line(~"**`a_b`**")).

literal_test() ->
    Same = fun(Text) -> ?assertEqual([{[], Text}], line(Text)) end,
    Same(~"shikisha_screen and rebar3_mutate"),
    Same(~"2 * 3 * 4"),
    Same(~"char *p, *q"),
    Same(~"src/*.erl"),
    Same(~"**/*.erl"),
    Same(~"an *unclosed start"),
    Same(~"an **unclosed start"),
    Same(~"a ` lone tick"),
    Same(~"[not a link] (really)"),
    Same(~"1. first"),
    Same(~"| a_b | c_d |"),
    Same(~"#123 and #!/bin/sh"),
    ?assertEqual([{[], ~"*not* _em_ `code`"}], line(~"\\*not\\* \\_em\\_ \\`code\\`")),
    ?assertEqual([{[], ~"C:\\dir"}], line(~"C:\\dir")).

code_span_test() ->
    ?assertEqual([{[], ~"run "}, {[cyan], ~"a_b *c*"}, {[], ~" now"}], line(~"run `a_b *c*` now")),
    ?assertEqual([{[cyan], ~"a`b"}], line(~"`` a`b ``")),
    ?assertEqual([{[cyan], ~" a"}], line(~"` a`")),
    ?assertEqual(
        [{[italic], ~"see "}, {[cyan, italic], ~"x*y"}, {[italic], ~" here"}],
        line(~"*see `x*y` here*")
    ).

link_test() ->
    ?assertEqual(
        [{[], ~"see "}, {[underline], ~"the docs"}, {[dim], ~" (https://x.dev/a_b)"}, {[], ~"."}],
        line(~"see [the docs](https://x.dev/a_b).")
    ),
    ?assertEqual([{[underline], ~"https://x.dev"}], line(~"[https://x.dev](https://x.dev)")),
    ?assertEqual(
        [{[bold, underline], ~"b"}, {[dim], ~" (u)"}], line(~"[**b**](u \"title\")")
    ),
    ?assertEqual(
        [{[], ~"[a] and "}, {[underline], ~"b"}, {[dim], ~" (u)"}], line(~"[a] and [b](u)")
    ),
    ?assertEqual([{[], ~"[]() [a]()"}], line(~"[]() [a]()")).

heading_test() ->
    ?assertEqual([{[bold, magenta], ~"Title"}], line(~"# Title")),
    ?assertEqual(
        [{[bold, magenta], ~"Deep "}, {[bold, cyan, magenta], ~"x"}], line(~"###### Deep `x`")
    ),
    ?assertEqual([{[], ~"####### seven"}], line(~"####### seven")).

list_test() ->
    ?assertEqual([{[cyan], ~"• "}, {[], ~"one"}], line(~"- one")),
    ?assertEqual([{[cyan], ~"  • "}, {[bold], ~"two"}], line(~"  * **two**")),
    ?assertEqual([{[cyan], ~"• "}, {[], ~"[ ] todo"}], line(~"+ [ ] todo")),
    ?assertEqual([{[], ~"-not a bullet"}], line(~"-not a bullet")).

quote_test() ->
    ?assertEqual([{[dim], ~"▏ "}, {[], ~"said "}, {[italic], ~"so"}], line(~"> said *so*")),
    ?assertEqual([{[dim], ~"▏ "}, {[cyan], ~"• "}, {[], ~"item"}], line(~">- item")),
    ?assertEqual([{[dim], ~"▏ "}], line(~">")).

rule_test() ->
    Rule = [{[dim], binary:copy(~"─", 40)}],
    ?assertEqual(Rule, line(~"---")),
    ?assertEqual(Rule, line(~"* * *")),
    ?assertEqual(Rule, line(~"  _____  ")),
    ?assertEqual([{[], ~"--"}], line(~"--")),
    ?assertEqual([{[], ~"|---|---|"}], line(~"|---|---|")).

fence_test() ->
    Text =
        ~"""
    before
    ```erlang
    f(_X) -> **ok**.

      indented
    ```
    after *it*
    """,
    ?assertEqual(
        [
            [{[], ~"before"}],
            [{[dim], ~"  ▏ "}, {[], ~"f("}, {[cyan], ~"_X"}, {[], ~") -> **ok**."}],
            [{[dim], ~"  ▏ "}],
            [{[dim], ~"  ▏ "}, {[], ~"  indented"}],
            [{[], ~"after "}, {[italic], ~"it"}]
        ],
        render(Text)
    ).

fence_language_test() ->
    Text = ~"```js title=x\nlet a; /* open\nstill */ 1\n```\n~~~\nlet\n~~~\n```diff\n+a\n```",
    ?assertEqual(
        [
            [{[dim], ~"  ▏ "}, {[magenta], ~"let"}, {[], ~" a; "}, {[dim], ~"/* open"}],
            [{[dim], ~"  ▏ "}, {[dim], ~"still */"}, {[], ~" "}, {[yellow], ~"1"}],
            [{[dim], ~"  ▏ "}, {[], ~"let"}],
            [{[dim], ~"  ▏ "}, {[green], ~"+a"}]
        ],
        render(Text)
    ).

fence_variants_test() ->
    Code = fun(Line) -> [{[dim], ~"  ▏ "}, {[], Line}] end,
    ?assertEqual([Code(~"```"), Code(~"x")], render(~"````\n```\nx\n`````")),
    ?assertEqual([Code(~"```")], render(~"~~~sh\n```\n~~~")),
    ?assertEqual([Code(~"  x")], render(~"  ```\n  x\n  ```\r")),
    ?assertEqual([Code(~"open"), [{[dim], ~"  ▏ "}]], render(~"```\nopen\n")),
    ?assertEqual(
        [[{[cyan], ~"inline"}, {[], ~" not a fence"}]], render(~"```inline``` not a fence")
    ).

long_line_test() ->
    Long = binary:copy(~"*a ", 2000),
    ?assertEqual([[{[], Long}]], render(Long)),
    Stars = <<(binary:copy(~"*", 3999))/binary, "a">>,
    ?assertEqual(Stars, iolist_to_binary([Text || {_, Text} <- line(Stars)])),
    Openers = binary:copy(~"*a _b ", 600),
    ?assertEqual([{[], Openers}], line(Openers)).

text_test() ->
    Text = ~"# T\n\n- **a** `b`\n> [c](d)\n```\ne\n```\nf_g",
    ?assertEqual(
        [~"T", ~"", ~"• a b", ~"▏ c (d)", ~"  ▏ e", ~"f_g"],
        [iolist_to_binary([Part || {_, Part} <- Line]) || Line <- render(Text)]
    ).

table_test() ->
    ?assertEqual(
        [
            [{[bold], ~"Repo"}, {[], ~"     "}, {[dim], ~" │ "}, {[bold], ~"Errors"}],
            [{[dim], ~"──────────┼───────"}],
            [{[], ~"agent_lab"}, {[dim], ~" │ "}, {[], ~"344"}, {[], ~"   "}],
            [{[], ~"shigoto"}, {[], ~"  "}, {[dim], ~" │ "}, {[], ~"0"}, {[], ~"     "}]
        ],
        render(~"| Repo | Errors |\n|---|---|\n| agent_lab | 344 |\n| shigoto | 0 |")
    ).

table_align_test() ->
    ?assertEqual(
        [
            [{[], ~"  "}, {[bold], ~"n"}, {[dim], ~" │ "}, {[], ~" "}, {[bold], ~"c"}, {[], ~" "}],
            [{[dim], ~"────┼────"}],
            [{[], ~"  "}, {[], ~"1"}, {[dim], ~" │ "}, {[], ~"abc"}],
            [{[], ~"100"}, {[dim], ~" │ "}, {[], ~" "}, {[], ~"d"}, {[], ~" "}]
        ],
        render(~"n | c\n--:|:-:\n1 | abc\n100 | d")
    ).

table_cells_test() ->
    [_Head, _Rule, Row] = render(~"| a | b |\n| - | - |\n| `x\\|y` **z** |"),
    ?assertEqual(
        [{[cyan], ~"x|y"}, {[], ~" "}, {[bold], ~"z"}, {[dim], ~" │ "}, {[], ~" "}], Row
    ),
    ?assertEqual(
        [[{[bold], ~"名前"}], [{[dim], ~"────"}], [{[], ~"ab"}, {[], ~"  "}]],
        render(~"| 名前 |\n|---|\n| ab |")
    ).

table_ends_test() ->
    ?assertEqual(
        [
            [{[bold], ~"a"}],
            [{[dim], ~"─"}],
            [{[], ~"1"}],
            [],
            [{[], ~"after | text"}]
        ],
        render(~"| a |\n|---|\n| 1 |\n\nafter | text")
    ),
    ?assertEqual(
        [[{[bold], ~"a"}], [{[dim], ~"─"}], [{[], ~"after"}]],
        render(~"| a |\n|---|\nafter")
    ).

not_table_test() ->
    Same = fun(Text) ->
        ?assertEqual([[{[], Line}] || Line <- binary:split(Text, ~"\n", [global])], render(Text))
    end,
    Same(~"| a | b |\n| c | d |"),
    Same(~"| a | b |\n|---|"),
    Same(~"| a |\n|-x-|"),
    Same(~"| a |\n| : |").

table_extra_cells_test() ->
    ?assertEqual(
        [[{[bold], ~"a"}], [{[dim], ~"─"}], [{[], ~"1"}]],
        render(~"| a |\n|---|\n| 1 | 2 |")
    ).

render(Text) ->
    shikisha_markdown:render(Text).

line(Text) ->
    [Line] = render(Text),
    Line.
