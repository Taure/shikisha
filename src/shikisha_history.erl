-module(shikisha_history).

-include_lib("kernel/include/file.hrl").

-export([beside/1, path/2, load/1, save/3, append/2, delete/1, keep_only/2, forget/1]).
-export([encode/2, frames/1, decode/1]).

%% The log of a session kept on disk, so that the session a later daemon
%% resumes shows what it wrote before. One file per session, in a directory
%% beside the socket: a header with the number of its oldest line, then one
%% frame per entry. Nothing in it is trusted when it is read back.

-define(VERSION, 1).
-define(FILE_MAX, (32 bsl 20)).
-define(FRAME_MAX, (1 bsl 20)).
-define(ENTRIES_MAX, 60000).
-define(FIRST_MAX, (1 bsl 48)).

-spec beside(file:filename_all()) -> binary().
beside(Socket) ->
    <<(chars(Socket))/binary, ".logs">>.

-spec path(file:filename_all(), shikisha_session:id()) -> binary().
path(Socket, Id) ->
    <<(beside(Socket))/binary, "/", (integer_to_binary(Id))/binary>>.

%% No file, or one that is not what `save/3` and `append/2` wrote, is an empty
%% log. Only a regular file of a sane size is opened at all.
-spec load(file:filename_all()) -> {non_neg_integer(), [shikisha_screen:entry()]}.
load(File) ->
    case file:read_link_info(File) of
        {ok, #file_info{type = regular, size = Size}} when Size =< ?FILE_MAX ->
            case file:read_file(File) of
                {ok, Bytes} -> decode(Bytes);
                {error, _} -> {0, []}
            end;
        _ ->
            {0, []}
    end.

%% The whole log, written beside the file and renamed over it. The file and
%% its directory are private before anything is written.
-spec save(file:filename_all(), non_neg_integer(), [shikisha_screen:entry()]) ->
    ok | {error, term()}.
save(File, First, Entries) ->
    Path = chars(File),
    Temporary = <<Path/binary, ".tmp">>,
    _ = file:delete(Temporary),
    maybe
        ok ?= directory(filename:dirname(Path)),
        {ok, Device} ?= file:open(Temporary, [write, exclusive, raw, binary]),
        ok ?= written(Device, Temporary, encode(First, Entries)),
        ok ?= file:rename(Temporary, Path)
    else
        {error, Reason} -> {error, Reason}
    end.

%% The entries after the ones the file holds. Only to a file `save/3` made.
-spec append(file:filename_all(), [shikisha_screen:entry()]) -> ok | {error, term()}.
append(_File, []) ->
    ok;
append(File, Entries) ->
    case file:read_link_info(File) of
        {ok, #file_info{type = regular}} -> file:write_file(File, frames(Entries), [append, raw]);
        {ok, _} -> {error, not_a_log};
        {error, Reason} -> {error, Reason}
    end.

-spec delete(file:filename_all()) -> ok.
delete(File) ->
    _ = file:delete(File),
    _ = file:delete(<<(chars(File))/binary, ".tmp">>),
    ok.

%% Every file in the directory that is not the log of one of `Ids`.
-spec keep_only(file:filename_all(), [shikisha_session:id()]) -> ok.
keep_only(Socket, Ids) ->
    Kept = [integer_to_binary(Id) || Id <- Ids],
    Dir = beside(Socket),
    _ = [delete_in(Dir, Name) || Name <- listed(Dir), not lists:member(Name, Kept)],
    ok.

%% Every log, and the directory.
-spec forget(file:filename_all()) -> ok.
forget(Socket) ->
    Dir = beside(Socket),
    _ = [delete_in(Dir, Name) || Name <- listed(Dir)],
    _ = file:del_dir(Dir),
    ok.

listed(Dir) ->
    case file:list_dir(Dir) of
        {ok, Names} -> [chars(Name) || Name <- Names];
        {error, _} -> []
    end.

%% `file:delete/1` removes no directory, and a link it removes is only the
%% link.
delete_in(Dir, Name) ->
    file:delete(<<Dir/binary, "/", Name/binary>>).

directory(Dir) ->
    case file:make_dir(Dir) of
        ok -> file:change_mode(Dir, 8#700);
        {error, eexist} -> ok;
        {error, Reason} -> {error, Reason}
    end.

written(Device, Temporary, Bytes) ->
    try
        maybe
            ok ?= file:change_mode(Temporary, 8#600),
            ok ?= file:write(Device, Bytes),
            file:sync(Device)
        end
    after
        file:close(Device)
    end.

-spec encode(non_neg_integer(), [shikisha_screen:entry()]) -> iodata().
encode(First, Entries) ->
    [frame({shikisha_history, ?VERSION, First}), frames(Entries)].

%% An entry too large for a frame is kept as a line that says so, so that
%% every line after it keeps its number.
-spec frames([shikisha_screen:entry()]) -> iodata().
frames(Entries) ->
    [framed(Entry) || Entry <- Entries].

framed(Entry) ->
    case term_to_binary(Entry) of
        Bytes when byte_size(Bytes) =< ?FRAME_MAX -> [<<(byte_size(Bytes)):32>>, Bytes];
        _ -> frame([{[yellow], ~"! a line too long to keep was left out"}])
    end.

frame(Term) ->
    Bytes = term_to_binary(Term),
    [<<(byte_size(Bytes)):32>>, Bytes].

%% Never fails. Read up to the first frame that is not a valid entry: a
%% daemon that died while it wrote leaves part of one at the end.
-spec decode(binary()) -> {non_neg_integer(), [shikisha_screen:entry()]}.
decode(<<Size:32, Head:Size/binary, Rest/binary>>) when Size =< ?FRAME_MAX ->
    case term(Head) of
        {ok, {shikisha_history, ?VERSION, First}} when
            is_integer(First), First >= 0, First =< ?FIRST_MAX
        ->
            {First, entries(Rest, ?ENTRIES_MAX)};
        _ ->
            {0, []}
    end;
decode(_Bytes) ->
    {0, []}.

entries(<<Size:32, Frame:Size/binary, Rest/binary>>, Left) when Size =< ?FRAME_MAX, Left > 0 ->
    case term(Frame) of
        {ok, Term} ->
            case entry(Term) of
                {ok, Entry} -> [Entry | entries(Rest, Left - 1)];
                error -> []
            end;
        error ->
            []
    end;
entries(_Bytes, _Left) ->
    [].

%% `safe` makes no atom and no function that this node does not know.
term(Bytes) ->
    try
        {ok, binary_to_term(Bytes, [safe])}
    catch
        error:badarg -> error
    end.

entry({prompt, Line}) -> kind(prompt, line(Line, []));
entry({detail, Line}) -> kind(detail, line(Line, []));
entry(Line) -> line(Line, []).

kind(Kind, {ok, Line}) -> {ok, {Kind, Line}};
kind(_Kind, error) -> error.

line([{Styles, Text} | Rest], Spans) when is_binary(Text) ->
    case styles(Styles, []) of
        {ok, Valid} -> line(Rest, [{Valid, Text} | Spans]);
        error -> error
    end;
line([], Spans) ->
    {ok, lists:reverse(Spans)};
line(_, _Spans) ->
    error.

styles([Style | Rest], Valid) ->
    case shikisha_screen:style(Style) of
        {ok, Known} -> styles(Rest, [Known | Valid]);
        error -> error
    end;
styles([], Valid) ->
    {ok, lists:reverse(Valid)};
styles(_, _Valid) ->
    error.

chars(Name) ->
    case unicode:characters_to_binary(Name) of
        Path when is_binary(Path) -> Path
    end.
