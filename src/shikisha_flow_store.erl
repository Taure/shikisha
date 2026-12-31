-module(shikisha_flow_store).

-include_lib("kernel/include/file.hrl").

-export([beside/1, load/1, save/2, encode/1, decode/1]).

-type role() :: sparring | author | reviewer.
-type step() :: #{
    role := role(),
    session := shikisha_session:id(),
    turns := non_neg_integer(),
    file := binary(),
    nudged := boolean(),
    prompt := binary()
}.
%% A step the daemon had no room for, tried again until it has.
-type held() :: #{
    state := briefing | authoring | reviewing | shipping,
    role := author | reviewer,
    file := binary(),
    prompt := binary()
}.
-type entry() :: #{
    id := pos_integer(),
    kind := shikisha_flow:kind(),
    state :=
        briefing
        | talking
        | authoring
        | reviewing
        | waiting
        | at_gate
        | shipping
        | pushing
        | landing,
    cwd := binary(),
    dir := binary(),
    home := binary(),
    task := binary(),
    round := pos_integer(),
    rounds := pos_integer(),
    reason := atom(),
    fallback := none | quota,
    fallback_seen := binary() | none,
    agents := #{author := shikisha_driver:agent(), reviewer := shikisha_driver:agent()},
    models := #{author := binary(), reviewer := binary()},
    modes := #{author => binary(), reviewer => binary()},
    size := shikisha_config:size() | none,
    sessions := #{author => shikisha_session:id(), reviewer => shikisha_session:id()},
    from := shikisha_session:id() | none,
    step := step() | none,
    base := binary() | none,
    shown := binary() | none,
    branch := binary() | none,
    pr := binary() | none,
    files := [binary()],
    started := integer(),
    spent := #{shikisha_session:id() => {non_neg_integer(), number(), non_neg_integer()}},
    held := held() | none,
    seen := binary() | none,
    proposal := shikisha_flow:header() | none,
    children := #{shikisha_flow:id() => shikisha_flow:state() | started},
    parent := shikisha_flow:id() | none
}.

-export_type([entry/0, step/0]).

-define(VERSION, 1).
-define(FILE_MAX, (1 bsl 20)).
-define(ENTRIES_MAX, 64).
-define(COUNT_MAX, 16#7FFFFFFF).
-define(ROUNDS_MAX, 100).
-define(TEXT_BYTES, 65536).
-define(URL_BYTES, 2048).
-define(STATES, [
    briefing, talking, authoring, reviewing, waiting, at_gate, shipping, pushing, landing
]).
-define(HELD_STATES, [briefing, authoring, reviewing, shipping]).
%% What a flow at its gate or done may give as its reason.
-define(REASONS, [
    none,
    accepted,
    round_limit,
    ready,
    green,
    no_checks,
    red,
    conflict,
    merge_failed,
    unwatched,
    no_changes,
    push_failed,
    commit_failed,
    no_verdict,
    missing,
    too_big,
    not_regular,
    not_text,
    approved,
    rejected,
    shipped,
    at_capacity,
    low_memory,
    proposed,
    closed,
    quota,
    quota_exhausted,
    stale_report,
    manual_review
]).
%% What a conductor last heard a flow it started was at.
-define(CHILD_STATES, [
    started,
    preparing,
    briefing,
    authoring,
    reviewing,
    waiting,
    at_gate,
    shipping,
    pushing,
    landing,
    merging,
    done,
    rejected,
    failed
]).
-define(CHILDREN_MAX, 256).
-define(SHA, ~B"^[0-9a-f]{64}\z").
-define(ROLES, [sparring, author, reviewer]).
-define(FILE_NAME, ~B"^[a-z]{2,8}(-[0-9]{1,6})?\.md\z").
-define(BASE, ~B"^[0-9a-f]{7,64}\z").
-define(BRANCH, ~B"^flow/[0-9]{8}-[0-9]{6}-[0-9]{1,10}\z").

%% Flows are saved beside the socket, as sessions are, and never in the
%% repository, where an agent writes.
-spec beside(file:filename_all()) -> binary().
beside(Socket) ->
    case unicode:characters_to_binary(Socket) of
        Path when is_binary(Path) -> <<Path/binary, ".flows">>
    end.

%% No file is no flows. A file that is there and is not what `save/2` wrote
%% is an error, so that nothing writes an empty one over it.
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
            {error, not_a_flows_file};
        {error, Reason} ->
            {error, Reason}
    end.

-spec save(file:filename_all(), [entry()]) -> ok | {error, term()}.
save(File, Entries) ->
    shikisha_store:replace(File, encode(Entries)).

-spec encode([entry()]) -> iodata().
encode(Entries) ->
    Sorted = lists:sort(fun(#{id := One}, #{id := Other}) -> One =< Other end, Entries),
    [json:encode(#{version => ?VERSION, flows => [json(Entry) || Entry <- Sorted]}), $\n].

%% Never fails: what is not a flow is left out.
-spec decode(binary()) -> [entry()].
decode(Bytes) ->
    case parsed(Bytes) of
        {ok, Entries} -> Entries;
        {error, not_a_flows_file} -> []
    end.

parsed(Bytes) ->
    try
        #{~"version" := ?VERSION, ~"flows" := Flows} = json:decode(Bytes),
        true = is_list(Flows),
        {ok, unique([Entry || Json <- Flows, {ok, Entry} <- [entry(Json)]], #{})}
    catch
        error:_ -> {error, not_a_flows_file}
    end.

json(
    #{step := Step, spent := Spent, reason := Reason, held := Held, children := Children} = Entry
) ->
    Plain = maps:map(
        fun(_Key, Value) -> nullable(Value) end,
        maps:without([step, spent, reason, held, children], Entry)
    ),
    Plain#{
        children => [
            #{id => Child, state => Now}
         || Child := Now <- maps:iterator(Children, ordered)
        ],
        reason => Reason,
        step => step_json(Step),
        held => step_json(Held),
        spent => [
            #{session => Session, turns => Turns, cost => Cost, tokens => Tokens}
         || Session := {Turns, Cost, Tokens} <- maps:iterator(Spent, ordered)
        ]
    }.

step_json(none) -> null;
step_json(Step) -> Step.

nullable(none) -> null;
nullable(Value) -> Value.

%% Every field is matched as it is read: names from closed sets, numbers in
%% a real range, paths inside the flow's directory, text that is text.
entry(#{~"id" := Id} = Json) when is_integer(Id), Id > 0, Id =< ?COUNT_MAX ->
    try
        Dir = path(maps:get(~"dir", Json)),
        Kind = named(maps:get(~"kind", Json), [plan, build, task, conduct]),
        {ok, Author} = shikisha_driver:agent(maps:get(~"author", maps:get(~"agents", Json))),
        {ok, Reviewer} = shikisha_driver:agent(maps:get(~"reviewer", maps:get(~"agents", Json))),
        Agents = #{author => Author, reviewer => Reviewer},
        Fallback = fallback(maps:get(~"fallback", Json, null)),
        Models = models(maps:get(~"models", Json, #{}), Author, Reviewer, Fallback),
        Entry = #{
            id => Id,
            kind => Kind,
            state => named(maps:get(~"state", Json), ?STATES),
            cwd => path(maps:get(~"cwd", Json)),
            dir => Dir,
            home => path(maps:get(~"home", Json, Dir)),
            task => text(maps:get(~"task", Json)),
            round => bounded(maps:get(~"round", Json)),
            rounds => bounded(maps:get(~"rounds", Json)),
            reason => named(maps:get(~"reason", Json), ?REASONS),
            fallback => Fallback,
            fallback_seen => fallback_seen(maps:get(~"fallback_seen", Json, null)),
            agents => Agents,
            models => Models,
            modes => modes(Json, Kind, Agents, Models),
            size => sized(maps:get(~"size", Json, null)),
            sessions => sessions(maps:get(~"sessions", Json)),
            from => session_or_none(maps:get(~"from", Json)),
            step => step(maps:get(~"step", Json), Dir),
            base => matched(maps:get(~"base", Json), ?BASE),
            shown => matched(maps:get(~"shown", Json, null), ?BASE),
            branch => matched(maps:get(~"branch", Json), ?BRANCH),
            pr => url(maps:get(~"pr", Json)),
            files => [name(Name) || Name <- list(maps:get(~"files", Json))],
            started => started(maps:get(~"started", Json)),
            spent => spent(maps:get(~"spent", Json)),
            held => held(maps:get(~"held", Json, null), Dir),
            seen => matched(maps:get(~"seen", Json, null), ?SHA),
            proposal => proposal(maps:get(~"proposal", Json, null)),
            children => children(maps:get(~"children", Json, [])),
            parent => parent(maps:get(~"parent", Json, null))
        },
        true = waits(Entry),
        {ok, Entry}
    catch
        error:_ -> error
    end;
entry(_Json) ->
    error.

%% A model no longer listed for its agent is left out: the role runs the
%% agent's own. A marked quota fallback keeps both exact pins instead, so
%% restore can validate them rather than silently running another model.
models(Json, Author, Reviewer, none) when is_map(Json) ->
    #{
        author => shikisha_driver:model(Author, maps:get(~"author", Json, <<>>)),
        reviewer => shikisha_driver:model(Reviewer, maps:get(~"reviewer", Json, <<>>))
    };
models(Json, _Author, _Reviewer, quota) when is_map(Json) ->
    #{
        author => text(maps:get(~"author", Json, <<>>)),
        reviewer => text(maps:get(~"reviewer", Json, <<>>))
    }.

modes(#{~"modes" := Json}, Kind, Agents, Models) when is_map(Json) ->
    true = lists:all(
        fun(Key) -> Key =:= ~"author" orelse Key =:= ~"reviewer" end,
        maps:keys(Json)
    ),
    maps:from_list([
        {Role, Chosen}
     || {Role, Key} <- [{author, ~"author"}, {reviewer, ~"reviewer"}],
        {ok, Chosen} <- [maps:find(Key, Json)],
        ok <- [checked_mode(Role, Kind, Agents, Models, Chosen)]
    ]);
modes(#{~"modes" := _Json}, _Kind, _Agents, _Models) ->
    erlang:error(bad_modes);
modes(_Json, _Kind, _Agents, _Models) ->
    #{}.

checked_mode(Role, Kind, Agents, Models, Chosen) ->
    Placement =
        case Kind of
            conduct -> conduct;
            _ -> Role
        end,
    Agent = maps:get(Role, Agents),
    Model = maps:get(Role, Models),
    {ok, _Role} = shikisha_config:check(Placement, Agent, Model, {present, Chosen}),
    ok.

fallback(null) -> none;
fallback(~"quota") -> quota.

fallback_seen(null) -> none;
fallback_seen(<<>>) -> <<>>;
fallback_seen(Text) -> matched(Text, ?SHA).

proposal(null) ->
    none;
proposal(#{} = Json) ->
    {ok, Title} = title(maps:get(~"title", Json)),
    Header = #{
        kind => named(maps:get(~"kind", Json), [plan, build, task]),
        size => named(maps:get(~"size", Json), shikisha_config:sizes()),
        title => Title
    },
    case Json of
        #{~"repo" := Repo} -> Header#{repo => plain_path(Repo)};
        #{} -> Header
    end.

title(Title) when is_binary(Title), byte_size(Title) =< 200 ->
    true = shikisha_proto:valid(Title),
    true = shikisha_flow:plain(Title),
    {ok, Title}.

children(List) when is_list(List), length(List) =< ?CHILDREN_MAX ->
    #{
        session(Child) => named(Now, ?CHILD_STATES)
     || #{~"id" := Child, ~"state" := Now} <- List
    }.

sized(null) -> none;
sized(Name) -> named(Name, shikisha_config:sizes()).

%% A flow waits for a session exactly when it holds a step.
waits(#{state := waiting, held := Held}) -> Held =/= none;
waits(#{held := Held}) -> Held =:= none.

named(Name, Allowed) when is_binary(Name) ->
    [Atom] = [Atom || Atom <- Allowed, atom_to_binary(Atom) =:= Name],
    Atom.

path(Path) when is_binary(Path), byte_size(Path) =< 4096 ->
    absolute = filename:pathtype(Path),
    true = shikisha_proto:valid(Path),
    Path.

plain_path(Path) ->
    true = shikisha_flow:plain(path(Path)),
    Path.

text(Text) when is_binary(Text), byte_size(Text) =< ?TEXT_BYTES ->
    true = shikisha_proto:valid(Text),
    Text.

bounded(Count) when is_integer(Count), Count > 0, Count =< ?ROUNDS_MAX -> Count.

session(Id) when is_integer(Id), Id > 0, Id =< ?COUNT_MAX -> Id.

parent(null) -> none;
parent(Id) when is_integer(Id), Id > 0, Id =< ?COUNT_MAX -> Id.

session_or_none(null) -> none;
session_or_none(Id) -> session(Id).

sessions(Json) when is_map(Json) ->
    #{
        Role => session(Id)
     || Role := Id <- #{
            author => maps:get(~"author", Json, none), reviewer => maps:get(~"reviewer", Json, none)
        },
        Id =/= none
    }.

%% The file of a step is in the flow's directory and is named as a flow
%% names its files.
in_dir(Path, Dir) ->
    File = path(Path),
    true = filename:dirname(File) =:= Dir,
    _ = name(filename:basename(File)),
    File.

step(null, _Dir) ->
    none;
step(#{} = Json, Dir) ->
    File = in_dir(maps:get(~"file", Json), Dir),
    Nudged = maps:get(~"nudged", Json),
    true = is_boolean(Nudged),
    #{
        role => named(maps:get(~"role", Json), ?ROLES),
        session => session(maps:get(~"session", Json)),
        turns => count(maps:get(~"turns", Json)),
        file => File,
        nudged => Nudged,
        prompt => text(maps:get(~"prompt", Json))
    }.

%% A file of a flow written before steps were held has none.
held(null, _Dir) ->
    none;
held(#{} = Json, Dir) ->
    #{
        state => named(maps:get(~"state", Json), ?HELD_STATES),
        role => named(maps:get(~"role", Json), [author, reviewer]),
        file => in_dir(maps:get(~"file", Json), Dir),
        prompt => text(maps:get(~"prompt", Json))
    }.

name(Name) when is_binary(Name) ->
    match = re:run(Name, ?FILE_NAME, [{capture, none}]),
    Name.

matched(null, _Pattern) ->
    none;
matched(Text, Pattern) when is_binary(Text) ->
    match = re:run(Text, Pattern, [{capture, none}]),
    Text.

url(null) ->
    none;
url(Url) when is_binary(Url), byte_size(Url) =< ?URL_BYTES ->
    true = shikisha_proto:valid(Url),
    Url.

list(List) when is_list(List), length(List) =< 1000 -> List.

started(Seconds) when is_integer(Seconds), Seconds >= 0, Seconds =< 1 bsl 40 -> Seconds.

count(Count) when is_integer(Count), Count >= 0, Count =< ?COUNT_MAX -> Count.

spent(List) ->
    #{
        session(Session) =>
            {
                count(Turns),
                shikisha_store:amount(Cost),
                shikisha_proto:count(maps:get(~"tokens", Spent, 0))
            }
     || #{~"session" := Session, ~"turns" := Turns, ~"cost" := Cost} = Spent <- list(List)
    }.

unique(_Entries, Seen) when map_size(Seen) >= ?ENTRIES_MAX ->
    [];
unique([#{id := Id} = Entry | Entries], Seen) when not is_map_key(Id, Seen) ->
    [Entry | unique(Entries, Seen#{Id => true})];
unique([_Again | Entries], Seen) ->
    unique(Entries, Seen);
unique([], _Seen) ->
    [].
