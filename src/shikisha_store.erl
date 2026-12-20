-module(shikisha_store).

-export([beside/1, load/1, save/2, encode/1, decode/1]).

-type entry() :: #{
    id := shikisha_session:id(),
    cwd := binary(),
    session_id := binary() | undefined,
    model := binary(),
    mode := binary(),
    title := binary(),
    turns := non_neg_integer(),
    cost := number()
}.

-export_type([entry/0]).

-define(VERSION, 1).
-define(TITLE_MAX, 200).
%% A session id and a model end up as arguments of `claude`. Neither may look
%% like a flag, whatever the file says.
-define(SESSION_ID, ~B"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$").
-define(MODEL, ~B"^([A-Za-z0-9][A-Za-z0-9._:\[\]-]{0,127})?$").

%% Sessions are saved beside the socket, so a daemon on a private socket never
%% reads or resumes the sessions of another one.
-spec beside(file:filename_all()) -> binary().
beside(Socket) ->
    <<(path(Socket))/binary, ".sessions">>.

-spec load(file:filename_all()) -> [entry()].
load(File) ->
    case file:read_file(File) of
        {ok, Bytes} -> decode(Bytes);
        {error, _} -> []
    end.

%% Written beside the file and renamed over it, so a daemon that dies in the
%% middle leaves the old file and not half of the new one.
-spec save(file:filename_all(), [entry()]) -> ok | {error, file:posix() | badarg | terminated}.
save(File, Entries) ->
    Temporary = <<(path(File))/binary, ".tmp">>,
    maybe
        ok ?= file:write_file(Temporary, encode(Entries)),
        ok ?= file:change_mode(Temporary, 8#600),
        ok ?= file:rename(Temporary, File)
    else
        {error, Reason} -> {error, Reason}
    end.

-spec encode([entry()]) -> iodata().
encode(Entries) ->
    Sorted = lists:sort(fun(#{id := One}, #{id := Other}) -> One =< Other end, Entries),
    [json:encode(#{version => ?VERSION, sessions => [json(Entry) || Entry <- Sorted]}), $\n].

%% Never fails: a file that is not what `encode/1` wrote gives no sessions, and
%% an entry that is not a valid one is left out.
-spec decode(binary()) -> [entry()].
decode(Bytes) ->
    try json:decode(Bytes) of
        #{~"version" := ?VERSION, ~"sessions" := Sessions} when is_list(Sessions) ->
            unique([Entry || Json <- Sessions, {ok, Entry} <- [entry(Json)]], #{});
        _ ->
            []
    catch
        error:_ -> []
    end.

json(#{session_id := Session, title := Title} = Entry) ->
    Entry#{session_id := nullable(Session), title := short(Title)}.

nullable(undefined) -> null;
nullable(Session) -> Session.

entry(#{~"id" := Id, ~"cwd" := Cwd} = Json) when is_integer(Id), Id > 0, is_binary(Cwd) ->
    Session = maps:get(~"session_id", Json, null),
    Model = maps:get(~"model", Json, ~""),
    case named(Session, ?SESSION_ID) orelse Session =:= null of
        true ->
            {ok, #{
                id => Id,
                cwd => Cwd,
                session_id => session(Session),
                model => model(Model),
                mode => mode(maps:get(~"mode", Json, ~"")),
                title => title(maps:get(~"title", Json, ~"")),
                turns => count(maps:get(~"turns", Json, 0)),
                cost => amount(maps:get(~"cost", Json, 0))
            }};
        false ->
            error
    end;
entry(_) ->
    error.

named(Name, Pattern) ->
    is_binary(Name) andalso re:run(Name, Pattern, [{capture, none}]) =:= match.

session(Session) when is_binary(Session) -> Session;
session(_) -> undefined.

model(Model) ->
    case named(Model, ?MODEL) of
        true when is_binary(Model) -> Model;
        _ -> ~""
    end.

%% Only a mode an operator may pick comes back, so the file cannot switch a
%% session to one that `shikisha_proto:modes/0` leaves out.
mode(Mode) ->
    case lists:member(Mode, shikisha_proto:modes()) of
        true when is_binary(Mode) -> Mode;
        _ -> ~""
    end.

title(Title) when is_binary(Title) -> short(Title);
title(_) -> ~"".

short(Title) ->
    case string:slice(Title, 0, ?TITLE_MAX) of
        Short when is_binary(Short) -> Short
    end.

count(Count) when is_integer(Count), Count >= 0 -> Count;
count(_) -> 0.

amount(Amount) when is_number(Amount), Amount >= 0 -> Amount;
amount(_) -> 0.

unique([#{id := Id} = Entry | Entries], Seen) when not is_map_key(Id, Seen) ->
    [Entry | unique(Entries, Seen#{Id => true})];
unique([_Again | Entries], Seen) ->
    unique(Entries, Seen);
unique([], _Seen) ->
    [].

path(File) ->
    case unicode:characters_to_binary(File) of
        Path when is_binary(Path) -> Path
    end.
