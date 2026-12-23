-module(shikisha_history_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

-define(TWO, [
    {prompt, [{[bold, cyan], ~"> "}, {[bold], ~"hi"}]},
    [{[], ~"échö: hi"}]
]).
-define(DETAIL, {detail, [{[dim], ~"out"}]}).
-define(SAID, {said, [{[], ~"said"}]}).
-define(REST, [?DETAIL, ?SAID, [{[green], ~"✓ done"}]]).
-define(ENTRIES, ?TWO ++ ?REST).

paths_test() ->
    ?assertEqual(~"/run/sock.logs", shikisha_history:beside("/run/sock")),
    ?assertEqual(~"/run/sock.logs/12", shikisha_history:path(~"/run/sock", 12)).

%% What is saved and appended reads back as it was, under the number of its
%% oldest line, and the file and its directory are private.
round_trip_test() ->
    with_dir(fun(Socket) ->
        File = shikisha_history:path(Socket, 1),
        ?assertEqual({0, []}, shikisha_history:load(File)),
        ?assertEqual({error, enoent}, shikisha_history:append(File, 0, ?ENTRIES)),
        {ok, Saved} = shikisha_history:save(File, 40, ?TWO),
        ?assertEqual({40, ?TWO}, shikisha_history:load(File)),
        {ok, Appended} = shikisha_history:append(File, Saved, ?REST),
        ?assertEqual({ok, Appended}, shikisha_history:append(File, Appended, [])),
        ?assertEqual(Appended, filelib:file_size(File)),
        ?assertEqual({40, ?ENTRIES}, shikisha_history:load(File)),
        ?assertEqual(8#600, access(File)),
        ?assertEqual(8#700, access(shikisha_history:beside(Socket))),
        %% A file that would grow past what is read back is full.
        ?assertEqual(full, shikisha_history:append(File, (32 bsl 20) - 10, ?REST)),
        ?assertEqual({40, ?ENTRIES}, shikisha_history:load(File)),
        {ok, _} = shikisha_history:save(File, 41, []),
        ?assertEqual({41, []}, shikisha_history:load(File)),
        ?assertNot(filelib:is_file(<<File/binary, ".tmp">>))
    end).

%% Reading stops at the first frame that is not an entry, and keeps those
%% before it: a daemon that died while it wrote leaves part of one.
decode_test_() ->
    Good = iolist_to_binary(shikisha_history:encode(7, ?ENTRIES)),
    Two = iolist_to_binary(shikisha_history:encode(7, ?TWO)),
    Torn = binary:part(Good, 0, byte_size(Good) - 3),
    [
        ?_assertEqual({7, ?ENTRIES}, shikisha_history:decode(Good)),
        ?_assertEqual({7, ?TWO ++ [?DETAIL, ?SAID]}, shikisha_history:decode(Torn)),
        ?_assertEqual({0, []}, shikisha_history:decode(<<>>)),
        %% A compressed term is never written, and could inflate past any log.
        ?_assertEqual(
            {7, ?TWO},
            shikisha_history:decode(
                <<Two/binary, (compressed([{[], binary:copy(~"x", 4096)}]))/binary>>
            )
        ),
        ?_assertEqual({0, []}, shikisha_history:decode(~"not a log")),
        ?_assertEqual({0, []}, shikisha_history:decode(framed({shikisha_history, 2, 0}))),
        ?_assertEqual({0, []}, shikisha_history:decode(framed({shikisha_history, 1, -1}))),
        ?_assertEqual({0, []}, shikisha_history:decode(framed([{[], ~"no header"}]))),
        ?_assertEqual(
            {7, ?TWO}, shikisha_history:decode(<<Two/binary, 0:32>>)
        ),
        ?_assertEqual(
            {7, ?TWO},
            shikisha_history:decode(<<Two/binary, (1 bsl 30):32, "x">>)
        )
    ].

%% An entry is only what a console can paint: spans of known styles and
%% binary text, plain or marked as a prompt, a detail or what was said.
invalid_entries_test_() ->
    Bad = [
        [{[blink], ~"unknown style"}],
        [{[], <<16#FF, 27, "[2J">>}],
        [{[bold], "a list"}],
        [{bold, ~"styles not a list"}],
        [{[bold], ~"x"} | as_is(tail)],
        {other, [{[], ~"x"}]},
        {prompt, nope},
        #{},
        42
    ],
    [
        ?_assertEqual(
            {0, [[{[], ~"before"}]]},
            shikisha_history:decode(
                iolist_to_binary([
                    shikisha_history:encode(0, [[{[], ~"before"}]]),
                    framed(Entry),
                    framed([{[], ~"after"}])
                ])
            )
        )
     || Entry <- Bad
    ].

%% `safe` makes no new atom: a style this node never knew stops the reading
%% rather than becoming one.
unknown_atom_test() ->
    Name = ~"shikisha_history_tests_never_an_atom",
    Atom = <<131, 119, (byte_size(Name)), Name/binary>>,
    Head = iolist_to_binary(shikisha_history:encode(0, [])),
    Frame =
        <<131, 108, 1:32, 104, 2, 108, 1:32, (binary:part(Atom, 1, byte_size(Atom) - 1))/binary,
            106, 109, 1:32, "x", 106>>,
    ?assertEqual(
        {0, []}, shikisha_history:decode(<<Head/binary, (byte_size(Frame)):32, Frame/binary>>)
    ),
    ?assertError(badarg, binary_to_existing_atom(Name)).

%% An entry too large for a frame is written as a line that says so, so the
%% lines after it keep their numbers.
too_large_test() ->
    Huge = [{[], binary:copy(~"x", 1 bsl 20)}],
    Bytes = iolist_to_binary(shikisha_history:encode(0, [Huge, [{[], ~"next"}]])),
    ?assert(byte_size(Bytes) < 1024),
    ?assertMatch(
        {0, [[{[yellow], <<"! a line too long", _/binary>>}], [{[], ~"next"}]]},
        shikisha_history:decode(Bytes)
    ).

%% Only a regular file of a sane size is read: not a link, a directory or a
%% file larger than any log.
load_bounds_test() ->
    with_dir(fun(Socket) ->
        File = shikisha_history:path(Socket, 1),
        {ok, _} = shikisha_history:save(File, 3, ?ENTRIES),
        Link = shikisha_history:path(Socket, 2),
        ok = file:make_symlink(File, Link),
        ?assertEqual({0, []}, shikisha_history:load(Link)),
        ?assertEqual({error, not_a_log}, shikisha_history:append(Link, 0, ?ENTRIES)),
        ?assertEqual({0, []}, shikisha_history:load(shikisha_history:beside(Socket))),
        {ok, Device} = file:open(File, [read, write, raw]),
        {ok, _} = file:position(Device, (32 bsl 20) + 1),
        ok = file:truncate(Device),
        ok = file:close(Device),
        ?assertEqual({0, []}, shikisha_history:load(File))
    end).

%% Only the logs of the sessions named stay; `forget/1` takes them all and
%% the directory. Neither removes a directory inside it.
tidy_test() ->
    with_dir(fun(Socket) ->
        Dir = shikisha_history:beside(Socket),
        [
            {ok, _} = shikisha_history:save(shikisha_history:path(Socket, Id), 0, [])
         || Id <- [1, 2, 3]
        ],
        ok = file:write_file(<<Dir/binary, "/2.tmp">>, ~""),
        ok = file:write_file(<<Dir/binary, "/notes">>, ~""),
        ok = file:make_dir(<<Dir/binary, "/inner">>),
        ok = shikisha_history:keep_only(Socket, [1, 3]),
        ?assertEqual({ok, ["1", "3", "inner", "notes"]}, sorted(file:list_dir(Dir))),
        ok = shikisha_history:delete(shikisha_history:path(Socket, 3)),
        ?assertEqual({ok, ["1", "inner", "notes"]}, sorted(file:list_dir(Dir))),
        ok = shikisha_history:forget(Socket),
        ?assertEqual({ok, ["inner", "notes"]}, sorted(file:list_dir(Dir))),
        ok = file:del_dir(<<Dir/binary, "/inner">>),
        ok = file:delete(<<Dir/binary, "/notes">>),
        ok = shikisha_history:forget(Socket),
        ?assertNot(filelib:is_dir(Dir)),
        ok = shikisha_history:forget(Socket)
    end).

%% Only the newest entries that fit in half of the largest file are written,
%% and the header numbers the oldest of them.
fits_test() ->
    with_dir(fun(Socket) ->
        File = shikisha_history:path(Socket, 1),
        Big = [{[], binary:copy(~"x", 900 * 1024)}],
        {ok, Size} = shikisha_history:save(File, 5, [Big || _ <- lists:seq(1, 40)]),
        ?assert(Size =< 16 bsl 20),
        {First, Kept} = shikisha_history:load(File),
        ?assertEqual(45, First + length(Kept)),
        ?assert(length(Kept) >= 17)
    end).

%% A directory of logs that is a link is not ours: nothing in it, or where it
%% leads, is deleted or written. Only the names the logs have are deleted.
link_test() ->
    with_dir(fun(Socket) ->
        Dir = shikisha_history:beside(Socket),
        Elsewhere = <<Dir/binary, "-elsewhere">>,
        ok = file:make_dir(Elsewhere),
        ok = file:write_file(<<Elsewhere/binary, "/7">>, ~"precious"),
        ok = file:make_symlink(Elsewhere, Dir),
        ok = shikisha_history:keep_only(Socket, []),
        ok = shikisha_history:forget(Socket),
        ?assertEqual({ok, ~"precious"}, file:read_file(<<Elsewhere/binary, "/7">>)),
        ?assertMatch({error, _}, shikisha_history:save(shikisha_history:path(Socket, 8), 0, [])),
        ?assertNot(filelib:is_file(<<Elsewhere/binary, "/8">>))
    end).

compressed(Term) ->
    Bytes = term_to_binary(Term, [compressed]),
    <<131, 80, _/binary>> = Bytes,
    <<(byte_size(Bytes)):32, Bytes/binary>>.

framed(Term) ->
    Bytes = term_to_binary(Term),
    <<(byte_size(Bytes)):32, Bytes/binary>>.

sorted({ok, Names}) -> {ok, lists:sort(Names)}.

with_dir(Test) ->
    Dir = temp_dir(),
    try
        Test(unicode:characters_to_binary(filename:join(Dir, "sock")))
    after
        file:del_dir_r(Dir)
    end.

access(Path) ->
    {ok, #file_info{mode = Mode}} = file:read_file_info(Path),
    true = is_integer(Mode),
    Mode band 8#777.

temp_dir() ->
    string:trim(os:cmd("mktemp -d /tmp/shikisha-history.XXXXXX")).

as_is(Term) ->
    Term.
