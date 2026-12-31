-module(shikisha_store).

-include_lib("kernel/include/file.hrl").

-export([
    beside/1,
    load/1,
    save/2,
    replace/2,
    encode/1,
    decode/1,
    opaque/1,
    argument/1,
    short/1,
    count/1,
    amount/1
]).

-type entry() :: #{
    id := shikisha_session:id(),
    agent := shikisha_driver:agent(),
    cwd := binary(),
    session_id := binary() | undefined,
    model := binary(),
    mode := binary(),
    title := binary(),
    turns := non_neg_integer(),
    cost := number(),
    tokens := non_neg_integer(),
    owner => pos_integer(),
    conductor => pos_integer(),
    inputs => binary(),
    quota => true
}.

-export_type([entry/0]).

-define(VERSION, 1).
-define(FILE_MAX, (1 bsl 20)).
-define(ENTRIES_MAX, 64).
-define(TITLE_MAX, 200).
-define(TITLE_BYTES, 800).
-define(PATH_BYTES, 4096).
-define(COUNT_MAX, 16#7FFFFFFF).
-define(COST_MAX, 1.0e9).
%% A session id and a model end up as arguments of `claude`. Neither may look
%% like a flag, whatever the file says.
-define(SESSION_ID, ~B"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z").
%% Another agent is handed its session id in a message, where it is a string
%% and nothing else.
-define(OPAQUE_ID, ~B"^[\x21-\x7E]{1,256}\z").
-define(MODEL, ~B"^([A-Za-z0-9][A-Za-z0-9._:\[\]-]{0,127})?\z").

%% Sessions are saved beside the socket, so a daemon on a private socket never
%% reads or resumes the sessions of another one.
-spec beside(file:filename_all()) -> binary().
beside(Socket) ->
    <<(path(Socket))/binary, ".sessions">>.

%% No file is no sessions. A file that is there and is not what `save/2`
%% wrote is an error, so that the caller does not write an empty one over it.
%% Only a regular file of a sane size is opened at all.
-spec load(file:filename_all()) -> {ok, [entry()]} | {error, term()}.
load(File) ->
    case file:read_link_info(File) of
        {error, enoent} ->
            {ok, []};
        {ok, #file_info{type = regular, size = Size}} when Size =< ?FILE_MAX ->
            case file:read_file(File) of
                {ok, Bytes} -> parsed(Bytes);
                {error, Reason} -> {error, Reason}
            end;
        {ok, _} ->
            {error, not_a_sessions_file};
        {error, Reason} ->
            {error, Reason}
    end.

%% Written beside the file and renamed over it, so a daemon that dies in the
%% middle leaves the old file and not half of the new one. The temporary file
%% is made anew and private before anything is written to it.
-spec save(file:filename_all(), [entry()]) -> ok | {error, term()}.
save(File, Entries) ->
    replace(File, encode(Entries)).

%% `File` holds `Bytes`, or what it held before.
-spec replace(file:filename_all(), iodata()) -> ok | {error, term()}.
replace(File, Bytes) ->
    Temporary = <<(path(File))/binary, ".tmp">>,
    _ = file:delete(Temporary),
    maybe
        {ok, Device} ?= file:open(Temporary, [write, exclusive, raw, binary]),
        ok ?= written(Device, Temporary, Bytes),
        ok ?= file:rename(Temporary, File)
    else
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

-spec encode([entry()]) -> iodata().
encode(Entries) ->
    Sorted = lists:sort(fun(#{id := One}, #{id := Other}) -> One =< Other end, Entries),
    [json:encode(#{version => ?VERSION, sessions => [json(Entry) || Entry <- Sorted]}), $\n].

%% Never fails: a file that is not what `encode/1` wrote gives no sessions, and
%% an entry that is not a valid one is left out.
-spec decode(binary()) -> [entry()].
decode(Bytes) ->
    case parsed(Bytes) of
        {ok, Entries} -> Entries;
        {error, not_a_sessions_file} -> []
    end.

-spec parsed(binary()) -> {ok, [entry()]} | {error, not_a_sessions_file}.
parsed(Bytes) ->
    try
        #{~"version" := ?VERSION, ~"sessions" := Sessions} = json:decode(Bytes),
        true = is_list(Sessions),
        {ok, unique([Entry || Json <- Sessions, {ok, Entry} <- [entry(Json)]], #{})}
    catch
        error:_ -> {error, not_a_sessions_file}
    end.

json(#{session_id := Session, title := Title} = Entry) ->
    Entry#{session_id := nullable(Session), title := short(Title)}.

nullable(undefined) -> null;
nullable(Session) -> Session.

%% A file from before there were other agents names none: its sessions are
%% of `claude`. A name that is no agent is no session.
entry(#{~"id" := Id, ~"cwd" := Cwd} = Json) when
    is_integer(Id), Id > 0, Id =< ?COUNT_MAX, is_binary(Cwd)
->
    case shikisha_driver:agent(maps:get(~"agent", Json, ~"claude")) of
        {ok, Agent} -> entry(Agent, Id, Cwd, Json);
        error -> error
    end;
entry(_) ->
    error.

entry(Agent, Id, Cwd, Json) ->
    Session = maps:get(~"session_id", Json, null),
    Model = maps:get(~"model", Json, ~""),
    case named(Session, pattern(Agent)) orelse Session =:= null of
        true ->
            Entry = #{
                id => Id,
                agent => Agent,
                cwd => Cwd,
                session_id => session(Session),
                model => shikisha_driver:model(Agent, model(Agent, Model)),
                mode => mode(Agent, maps:get(~"mode", Json, ~"")),
                title => title(maps:get(~"title", Json, ~"")),
                turns => count(maps:get(~"turns", Json, 0)),
                cost => amount(maps:get(~"cost", Json, 0)),
                tokens => shikisha_proto:count(maps:get(~"tokens", Json, 0))
            },
            Optional = maps:merge(maps:merge(flows(Json), inputs(Json)), quota(Json)),
            {ok, maps:merge(Entry, Optional)};
        false ->
            error
    end.

%% The flow that owns a session and the one it conducts, where they are
%% flow ids.
flows(Json) ->
    #{
        Key => Flow
     || {Key, Name} <- [{owner, ~"owner"}, {conductor, ~"conductor"}],
        Flow <- [maps:get(Name, Json, none)],
        is_integer(Flow),
        Flow > 0,
        Flow =< ?COUNT_MAX
    }.

%% The directory a flow gave its session to read, where it is an absolute
%% path of text.
inputs(#{~"inputs" := Inputs}) when is_binary(Inputs), byte_size(Inputs) =< ?PATH_BYTES ->
    case shikisha_proto:valid(Inputs) andalso filename:pathtype(Inputs) =:= absolute of
        true -> #{inputs => Inputs};
        false -> #{}
    end;
inputs(#{}) ->
    #{}.

quota(#{~"quota" := true}) -> #{quota => true};
quota(#{~"quota" := _Bad}) -> error(bad_quota);
quota(#{}) -> #{}.

%% The session id of claude and of pi becomes an argument and is matched as
%% one.
pattern(claude) -> ?SESSION_ID;
pattern(pi) -> ?SESSION_ID;
pattern(_Agent) -> ?OPAQUE_ID.

%% Whether the session id another agent gave can be saved and read back.
-spec opaque(term()) -> boolean().
opaque(Id) ->
    named(Id, ?OPAQUE_ID).

%% Whether a session id can be given to a CLI as an argument: it cannot read
%% as a flag.
-spec argument(term()) -> boolean().
argument(Id) ->
    named(Id, ?SESSION_ID).

named(Name, Pattern) ->
    is_binary(Name) andalso re:run(Name, Pattern, [{capture, none}]) =:= match.

session(Session) when is_binary(Session) -> Session;
session(_) -> undefined.

%% A model of claude becomes an argument and is matched as one. The model of
%% another agent is one the operator listed, checked by the caller.
model(claude, Model) ->
    case named(Model, ?MODEL) of
        true when is_binary(Model) -> Model;
        _ -> ~""
    end;
model(_Agent, Model) when is_binary(Model), byte_size(Model) =< 256 ->
    Model;
model(_Agent, _Model) ->
    ~"".

%% Only a mode an operator may pick comes back, so the file cannot switch a
%% session to one that the driver of its agent leaves out.
mode(Agent, Mode) ->
    case lists:member(Mode, shikisha_driver:modes(Agent)) of
        true when is_binary(Mode) -> Mode;
        _ -> ~""
    end.

title(Title) when is_binary(Title) -> short(Title);
title(_) -> ~"".

-spec short(binary()) -> binary().
short(Title) ->
    short(Title, ?TITLE_MAX).

%% Characters first, then bytes: one character can be any number of them.
short(Title, Max) ->
    case string:slice(Title, 0, Max) of
        Short when is_binary(Short), byte_size(Short) =< ?TITLE_BYTES -> Short;
        _ -> short(Title, Max div 2)
    end.

%% Numbers are shown and added to. One that is out of any real range is not
%% carried into a session.
-spec count(term()) -> non_neg_integer().
count(Count) when is_integer(Count), Count >= 0, Count =< ?COUNT_MAX -> Count;
count(_) -> 0.

-spec amount(term()) -> number().
amount(Amount) when is_number(Amount), Amount >= 0, Amount =< ?COST_MAX -> Amount;
amount(_) -> 0.

unique(_Entries, Seen) when map_size(Seen) >= ?ENTRIES_MAX ->
    [];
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
