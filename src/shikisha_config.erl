-module(shikisha_config).

-include_lib("kernel/include/file.hrl").
-include_lib("kernel/include/logger.hrl").

-export([path/0, load/0, load/1, decode/1, take/1]).
-export([
    role/1,
    entry/2,
    check/4,
    family/1,
    pair/1,
    conductor/0,
    fallback/0,
    sizes/0,
    sized/1,
    shown/1,
    mcp_entry/1
]).

-type size() :: small | medium | large.
-type key() :: plan | size().
-type placement() :: author | reviewer | conduct.
-type problem() ::
    {
        placement() | 'pair',
        invalid_agent
        | invalid_model
        | invalid_mode
        | {invalid_key, binary()}
        | missing_key
        | invalid_entry
        | same_family
    }.
-type invalid() :: #{key() | conductor | fallback => [problem()]}.
-type refusal() ::
    invalid_agent
    | invalid_model
    | invalid_mode
    | {invalid_key, binary()}
    | missing_key
    | invalid_entry.
-type role() :: #{agent := shikisha_driver:agent(), model := binary(), mode => binary()}.
-type pair() :: #{author := role(), reviewer := role()}.
-type config() :: #{
    models := #{shikisha_driver:agent() => [binary()]},
    families := [{binary(), binary()}],
    flows := #{key() => pair()},
    conductor := role() | none,
    fallback := pair() | none,
    sandbox := sandbox(),
    notify := [string()] | none,
    orders := [shikisha_orders:order()],
    mcp := [shikisha_driver:mcp()],
    invalid => invalid()
}.
%% The agents whose commands run in a box, and the calls a standing order
%% lets through there (`docs/adr/0001-sandbox.md`).
-type sandbox() :: #{agents := [shikisha_driver:agent()], allow := [binary()]}.

-export_type([size/0, key/0, placement/0, problem/0, invalid/0, role/0, pair/0, config/0]).

-define(FILE_MAX, 65536).
-define(NOTIFY_ARGS, 16).
-define(NOTIFY_BYTES, 4096).
-define(MCP_MAX, 8).
-define(NAME_MAX, 64).
-define(PATH_MAX, 4096).
-define(MCP_ARGS, 16).
-define(ROLES, #{author => opencode, reviewer => vibe}).
-define(AGENT_FAMILIES, #{
    claude => ~"claude", opencode => ~"kimi", vibe => ~"mistral", pi => ~"pi"
}).
%% A model is of the family of the first of these its name holds, whoever
%% serves it: Berget serves a Mistral model, and GLM and DeepSeek are served
%% by both providers.
-define(FAMILIES, [
    {~"claude", ~"claude"},
    {~"opus", ~"claude"},
    {~"sonnet", ~"claude"},
    {~"haiku", ~"claude"},
    {~"mistral", ~"mistral"},
    {~"devstral", ~"mistral"},
    {~"magistral", ~"mistral"},
    {~"codestral", ~"mistral"},
    {~"ministral", ~"mistral"},
    {~"pixtral", ~"mistral"},
    {~"deepseek", ~"deepseek"},
    {~"glm", ~"glm"},
    {~"kimi", ~"kimi"},
    {~"moonshot", ~"kimi"},
    {~"gemma", ~"google"},
    {~"gemini", ~"google"},
    {~"qwen", ~"qwen"},
    {~"llama", ~"meta"},
    {~"gpt", ~"openai"}
]).

%% `SHIKISHA_CONFIG`, else `config.json` in the `shikisha` directory of the
%% user's configuration.
-spec path() -> file:filename_all() | none.
path() ->
    case os:getenv("SHIKISHA_CONFIG") of
        Given when is_list(Given), Given =/= "" ->
            Given;
        _ ->
            case {os:getenv("XDG_CONFIG_HOME"), os:getenv("HOME")} of
                {[$/ | _] = Config, _} -> filename:join([Config, "shikisha", "config.json"]);
                {_, [$/ | _] = Home} -> filename:join([Home, ".config", "shikisha", "config.json"]);
                _ -> none
            end
    end.

%% Read when the daemon starts. A file that is not there is no settings; one
%% that cannot be read is left out whole, and the log says why.
-spec load() -> ok.
load() ->
    case path() of
        none -> revoked();
        Path -> load(Path)
    end.

-spec load(file:filename_all()) -> ok.
load(Path) ->
    case read(Path) of
        {ok, Bytes} ->
            case decode(Bytes) of
                {ok, Config, Skipped} ->
                    _ = [?LOG_WARNING(#{msg => config_skipped, what => What}) || What <- Skipped],
                    take(Config);
                {error, Reason} ->
                    ignored(Reason)
            end;
        none ->
            revoked();
        {error, Reason} ->
            ignored(Reason)
    end.

%% A file that is gone, or cannot be read, leaves no standing order in
%% force: an operator revokes one by breaking the file as by editing it.
ignored(Reason) ->
    ?LOG_WARNING(#{msg => config_ignored, reason => Reason}),
    revoked().

revoked() ->
    ok = application:set_env(shikisha, orders, []),
    ok = application:set_env(shikisha, mcp_servers, []),
    application:set_env(shikisha, flow_invalid, #{}).

read(Path) ->
    case file:read_link_info(Path) of
        {error, enoent} ->
            none;
        {ok, #file_info{type = regular, size = Size, mode = Mode, uid = Owner}} when
            Size =< ?FILE_MAX, is_integer(Mode), Mode band 8#022 =:= 0
        ->
            case shikisha_server:me() of
                Me when Me =:= undefined; Me =:= Owner -> file:read_file(Path);
                _ -> {error, not_owned}
            end;
        {ok, #file_info{type = regular, size = Size}} when Size =< ?FILE_MAX ->
            {error, shared};
        {ok, #file_info{type = regular}} ->
            {error, too_big};
        {ok, _} ->
            {error, not_regular};
        {error, Reason} ->
            {error, Reason}
    end.

%% The settings of the file, and what in it was left out. Names are matched
%% against closed sets; no name in it becomes an atom.
-spec decode(binary()) -> {ok, config(), [binary()]} | {error, not_json | not_an_object}.
decode(Bytes) ->
    try json:decode(Bytes) of
        #{} = Json ->
            try
                decoded(Json)
            catch
                error:_ -> {error, not_an_object}
            end;
        _ ->
            {error, not_an_object}
    catch
        error:_ -> {error, not_json}
    end.

decoded(Json) ->
    Families = families(maps:get(~"families", Json, #{})),
    {Flows, Skipped, FlowInvalid} = flows(maps:get(~"flows", Json, #{}), Families),
    {Conductor, Unled, ConductorInvalid} =
        case maps:get(~"conductor", Json, null) of
            null ->
                {none, [], #{}};
            Given ->
                case entry(conduct, Given) of
                    {ok, Role} ->
                        {Role, [], #{}};
                    {error, Reason} ->
                        {none, [~"conductor"], #{conductor => [{conduct, Reason}]}}
                end
        end,
    {Fallback, Unbacked, FallbackInvalid} = fallback(maps:get(~"fallback", Json, null)),
    {Notify, Unheard} =
        case notify(maps:get(~"notify", Json, null)) of
            {ok, Command} -> {Command, []};
            error -> {none, [~"notify"]}
        end,
    {Orders, Unordered} = shikisha_orders:decode(
        maps:get(~"orders", Json, null), erlang:system_time(second)
    ),
    {Mcp, Unserved} = mcp(maps:get(~"mcp", Json, null)),
    Config = #{
        orders => Orders,
        models => models(maps:get(~"models", Json, #{})),
        families => Families,
        flows => Flows,
        conductor => Conductor,
        fallback => Fallback,
        sandbox => sandbox(maps:get(~"sandbox", Json, #{})),
        notify => Notify,
        mcp => Mcp,
        invalid => maps:merge(maps:merge(FlowInvalid, ConductorInvalid), FallbackInvalid)
    },
    {ok, Config, Skipped ++ Unled ++ Unbacked ++ Unheard ++ Unordered ++ Unserved}.

%% The MCP servers the operator lists for a conductor's ACP session: at most
%% eight entries, each named uniquely and checked by `mcp_entry/1`. One that is
%% wrong is left out and named, never with its command or arguments.
mcp(null) ->
    {[], []};
mcp(List) when is_list(List), length(List) =< ?MCP_MAX ->
    servers(List, #{}, [], []);
mcp(_Json) ->
    {[], [~"mcp"]}.

servers([], _Seen, Servers, Skipped) ->
    {lists:reverse(Servers), lists:reverse(Skipped)};
servers([Json | Rest], Seen, Servers, Skipped) ->
    case candidate(Json) of
        {ok, #{name := Name} = Server} ->
            case maps:is_key(Name, Seen) of
                true -> servers(Rest, Seen, Servers, [skipped(Json) | Skipped]);
                false -> servers(Rest, Seen#{Name => true}, [Server | Servers], Skipped)
            end;
        error ->
            servers(Rest, Seen, Servers, [skipped(Json) | Skipped])
    end.

candidate(#{~"name" := Name, ~"command" := Command, ~"args" := Args} = Json) when
    map_size(Json) =:= 3
->
    mcp_entry(#{name => Name, command => Command, args => Args, env => []});
candidate(_Json) ->
    error.

skipped(#{~"name" := Name}) when is_binary(Name) ->
    case mcp_name(Name) of
        true -> <<"mcp: ", Name/binary>>;
        false -> ~"mcp"
    end;
skipped(_Json) ->
    ~"mcp".

%% One MCP server entry, as the config file writes it and as the daemon reads
%% it back from the environment.
-spec mcp_entry(term()) -> {ok, shikisha_driver:mcp()} | error.
mcp_entry(#{name := Name, command := Command, args := Args, env := []}) when
    is_binary(Name), is_binary(Command), is_list(Args)
->
    maybe
        true ?= mcp_name(Name),
        true ?= Name =/= ~"shikisha",
        true ?= command(Command),
        {ok, Words} ?= words(Args),
        true ?= length(Words) =< ?MCP_ARGS,
        {ok, #{name => Name, command => Command, args => Words, env => []}}
    else
        _ -> error
    end;
mcp_entry(_Candidate) ->
    error.

mcp_name(Name) ->
    byte_size(Name) > 0 andalso byte_size(Name) =< ?NAME_MAX andalso
        binary:first(Name) =/= $- andalso
        shikisha_proto:valid(Name) andalso
        lists:all(
            fun(C) ->
                (C >= $a andalso C =< $z) orelse (C >= $0 andalso C =< $9) orelse C =:= $- orelse
                    C =:= $_
            end,
            binary_to_list(Name)
        ).

command(<<$/, _/binary>> = Command) ->
    byte_size(Command) > 1 andalso byte_size(Command) =< ?PATH_MAX andalso
        shikisha_proto:valid(Command) andalso
        binary:last(Command) =/= $/ andalso
        not control(Command);
command(_Command) ->
    false.

control(Bytes) ->
    lists:any(fun(C) -> C < 32 orelse C =:= 127 end, binary_to_list(Bytes)).

words([]) ->
    {ok, []};
words([Arg | Rest]) when is_binary(Arg) ->
    case arg(Arg) of
        true ->
            case words(Rest) of
                {ok, Args} -> {ok, [Arg | Args]};
                error -> error
            end;
        false ->
            error
    end;
words(_Args) ->
    error.

arg(Arg) ->
    byte_size(Arg) =< ?PATH_MAX andalso shikisha_proto:valid(Arg) andalso
        binary:match(Arg, <<0>>) =:= nomatch.

%% The command that tells the operator what waits: a program by its full
%% path and its fixed arguments, text all of it.
notify(null) ->
    {ok, none};
notify([<<"/", _/binary>> | _] = Words) when length(Words) =< ?NOTIFY_ARGS ->
    case
        [
            Chars
         || Word <- Words, word(Word), Chars <- [unicode:characters_to_list(Word)], is_list(Chars)
        ]
    of
        Command when length(Command) =:= length(Words) -> {ok, Command};
        _ -> error
    end;
notify(_Json) ->
    error.

word(Word) ->
    is_binary(Word) andalso Word =/= <<>> andalso byte_size(Word) =< ?NOTIFY_BYTES andalso
        shikisha_proto:valid(Word) andalso binary:match(Word, <<0>>) =:= nomatch.

models(#{} = Json) ->
    #{
        Agent => [Model || Model <- Given, is_binary(Model), shikisha_driver:named(Model)]
     || Name := Given <- Json,
        is_list(Given),
        {ok, Agent} <- [shikisha_driver:agent(Name)]
    };
models(_Json) ->
    #{}.

sandbox(#{} = Json) ->
    Agents =
        case maps:get(~"agents", Json, []) of
            Names when is_list(Names) ->
                lists:usort([Agent || Name <- Names, {ok, Agent} <- [shikisha_driver:agent(Name)]]);
            _ ->
                []
        end,
    #{agents => Agents, allow => shikisha_sandbox:allowed(maps:get(~"allow", Json, []))};
sandbox(_Json) ->
    #{agents => [], allow => []}.

families(#{} = Json) ->
    [
        {lower(Part), Family}
     || Part := Family <- maps:iterator(Json, ordered),
        is_binary(Part),
        is_binary(Family),
        Part =/= <<>>,
        Family =/= <<>>,
        byte_size(Part) =< 64,
        byte_size(Family) =< 64,
        shikisha_proto:valid(Part),
        shikisha_proto:valid(Family)
    ];
families(_Json) ->
    [].

flows(#{} = Json, Families) ->
    Read = [
        {Key, Name, pair(maps:get(Name, Json), Families)}
     || Key <- keys(), Name <- [atom_to_binary(Key)], is_map_key(Name, Json)
    ],
    Flows = #{Key => Pair || {Key, _, {ok, Pair}} <- Read},
    Skipped = [Name || {_, Name, {error, _}} <- Read],
    Invalid = #{Key => Reasons || {Key, _, {error, Reasons}} <- Read},
    {Flows, Skipped, Invalid};
flows(_Json, _Families) ->
    {#{}, [~"flows"], #{}}.

%% The two roles of a pair, each checked for the place it fills. The family
%% rule is the caller's: a flow pair keeps it, the operator's explicit
%% fallback pair does not.
pair_roles(#{} = Json) ->
    Author = pair_entry(author, maps:find(~"author", Json)),
    Reviewer = pair_entry(reviewer, maps:find(~"reviewer", Json)),
    Invalid = [
        {Role, Reason}
     || {Role, {error, Reason}} <- [{author, Author}, {reviewer, Reviewer}]
    ],
    case {Author, Reviewer, Invalid} of
        {{ok, One}, {ok, Other}, []} ->
            {ok, #{author => One, reviewer => Other}};
        {_, _, _} ->
            {error, Invalid}
    end;
pair_roles(_Json) ->
    {error, [{pair, invalid_entry}]}.

%% A pair whose two models are of one family is no pair: a review by the
%% model that wrote the work is no review.
pair(Json, Families) ->
    case pair_roles(Json) of
        {ok, #{author := One, reviewer := Other} = Pair} ->
            case family(One, Families) =:= family(Other, Families) of
                true -> {error, [{pair, same_family}]};
                false -> {ok, Pair}
            end;
        {error, _Reasons} = Error ->
            Error
    end.

%% The fallback pair as the file writes it: decoded by the pair checks, but
%% without the family rule, which only a flow pair keeps. Absent is none;
%% wrong is left out whole and named under the key `fallback`.
fallback(null) ->
    {none, [], #{}};
fallback(Given) ->
    case pair_roles(Given) of
        {ok, Pair} ->
            {Pair, [], #{}};
        {error, Reasons} ->
            {none, [~"fallback"], #{fallback => Reasons}}
    end.

pair_entry(_Role, error) ->
    {error, missing_key};
pair_entry(Role, {ok, Given}) ->
    entry(Role, Given).

%% The settings take effect: the models the file names may be given, as
%% well as those listed for each agent.
-spec take(config()) -> ok.
take(
    #{
        models := Models,
        families := Families,
        flows := Flows,
        conductor := Conductor,
        fallback := Fallback,
        sandbox := Sandbox,
        notify := Notify,
        orders := Orders,
        mcp := Mcp
    } = Config
) ->
    Invalid = maps:get(invalid, Config, #{}),
    ok = application:set_env(shikisha, sandbox, Sandbox),
    ok = application:set_env(shikisha, orders, Orders),
    ok = application:set_env(shikisha, mcp_servers, Mcp),
    case Notify of
        none -> application:unset_env(shikisha, notify);
        _ -> application:set_env(shikisha, notify, Notify)
    end,
    Named =
        [
            {Agent, Model}
         || #{author := One, reviewer := Other} <- maps:values(Flows) ++ [Fallback],
            #{agent := Agent, model := Model} <- [One, Other],
            Model =/= <<>>
        ] ++ [{Agent, Model} || #{agent := Agent, model := Model} <- [Conductor], Model =/= <<>>],
    Listed = maps:fold(fun allow/3, current(), Models),
    All = lists:foldl(fun({Agent, Model}, Acc) -> allow(Agent, [Model], Acc) end, Listed, Named),
    ok = application:set_env(shikisha, models, All),
    ok = application:set_env(shikisha, model_families, Families),
    ok = application:set_env(shikisha, flow_pairs, Flows),
    ok = application:set_env(shikisha, flow_invalid, Invalid),
    case Conductor of
        none -> application:unset_env(shikisha, conductor);
        _ -> application:set_env(shikisha, conductor, Conductor)
    end,
    case Fallback of
        none -> application:unset_env(shikisha, fallback);
        _ -> application:set_env(shikisha, fallback, Fallback)
    end.

current() ->
    case application:get_env(shikisha, models) of
        {ok, #{} = Models} -> Models;
        _ -> #{}
    end.

allow(Agent, Given, Models) ->
    Had =
        case Models of
            #{Agent := List} when is_list(List) -> List;
            #{} -> []
        end,
    Models#{Agent => Had ++ [Model || Model <- Given, not lists:member(Model, Had)]}.

%% An agent, or an agent and a model as `agent:model`, or an object with
%% exactly `agent`, optional `model` and optional `mode`. A name from a peer or
%% a file is matched against the closed set of agents.
-spec role(term()) -> {ok, role()} | error.
role(Name) when is_atom(Name); is_binary(Name) ->
    case entry(author, Name) of
        {ok, Role} -> {ok, Role};
        {error, _Reason} -> error
    end;
role(_Name) ->
    error.

%% One role checked for the place it fills. A reviewer may use the Vibe
%% classifier, which still asks on risky calls; an author or conductor may
%% opt into a classifier mode as well.
-spec entry(placement(), term()) -> {ok, role()} | {error, refusal()}.
entry(Role, Value) when is_atom(Value) ->
    check(Role, Value, <<>>, absent);
entry(Role, Value) when is_binary(Value) ->
    {Agent, Model} =
        case binary:split(Value, ~":") of
            [One] -> {One, <<>>};
            [One, Other] -> {One, Other}
        end,
    check(Role, Agent, Model, absent);
entry(Role, #{} = Json) ->
    case unknown(Json) of
        {error, Key} ->
            {error, {invalid_key, Key}};
        ok ->
            Mode =
                case maps:find(~"mode", Json) of
                    error -> absent;
                    {ok, Given} -> {present, Given}
                end,
            case maps:find(~"agent", Json) of
                error ->
                    {error, missing_key};
                {ok, Agent} ->
                    Model = maps:get(~"model", Json, <<>>),
                    check(Role, Agent, Model, Mode)
            end
    end;
entry(_Role, _Value) ->
    {error, invalid_agent}.

unknown(Json) ->
    Allowed = [~"agent", ~"model", ~"mode"],
    case lists:sort([Key || Key <- maps:keys(Json), not lists:member(Key, Allowed)]) of
        [Key | _] -> {error, key_name(Key)};
        [] -> ok
    end.

key_name(Key) when is_binary(Key) ->
    Key;
key_name(Key) ->
    iolist_to_binary(io_lib:format("~0tp", [Key])).

-spec check(placement(), term(), term(), absent | {present, term()}) ->
    {ok, role()} | {error, refusal()}.
check(Role, AgentName, Model, Mode) ->
    case agent(AgentName) of
        {ok, Agent} ->
            case model_ok(Model) of
                true ->
                    case mode(Role, Agent, Mode) of
                        {ok, Chosen} -> {ok, role_map(Agent, Model, Chosen)};
                        {error, Reason} -> {error, Reason}
                    end;
                false ->
                    {error, invalid_model}
            end;
        error ->
            {error, invalid_agent}
    end.

agent(Name) when is_atom(Name); is_binary(Name) ->
    shikisha_driver:agent(Name);
agent(_Name) ->
    error.

model_ok(Model) when is_binary(Model) ->
    Model =:= <<>> orelse shikisha_driver:named(Model);
model_ok(_Model) ->
    false.

mode(_Role, _Agent, absent) ->
    {ok, absent};
mode(Role, Agent, {present, Chosen}) when is_binary(Chosen) ->
    case lists:member(Chosen, shikisha_driver:modes(Agent)) of
        true ->
            case asks(Role, Agent, Chosen) of
                true -> {ok, {present, Chosen}};
                false -> {error, invalid_mode}
            end;
        false ->
            {error, invalid_mode}
    end;
mode(_Role, _Agent, {present, _Chosen}) ->
    {error, invalid_mode}.

asks(Role, Agent, Chosen) when Role =:= author; Role =:= conduct ->
    asking(Agent, Chosen) orelse opt_in(Agent, Chosen);
asks(reviewer, vibe, ~"smart-approve") ->
    true;
asks(reviewer, Agent, Chosen) ->
    asking(Agent, Chosen).

asking(claude, ~"default") -> true;
asking(vibe, ~"ask") -> true;
asking(pi, ~"ask") -> true;
asking(_Agent, _Chosen) -> false.

%% Classifiers an author or conductor may opt into; the reviewer's own
%% opt-in is the Vibe clause in asks/3 above.
opt_in(vibe, ~"smart-approve") -> true;
opt_in(claude, ~"auto") -> true;
opt_in(_Agent, _Chosen) -> false.

role_map(Agent, Model, absent) ->
    #{agent => Agent, model => Model};
role_map(Agent, Model, {present, Chosen}) ->
    #{agent => Agent, model => Model, mode => Chosen}.

%% The family of the model a role runs, or of its agent where it runs the
%% agent's own.
-spec family(role()) -> binary().
family(Role) ->
    Families =
        case application:get_env(shikisha, model_families) of
            {ok, Given} when is_list(Given) -> Given;
            _ -> []
        end,
    family(Role, Families).

family(#{agent := Agent, model := <<>>}, _Families) ->
    Agents =
        case application:get_env(shikisha, flow_families) of
            {ok, #{} = Given} -> maps:merge(?AGENT_FAMILIES, Given);
            _ -> ?AGENT_FAMILIES
        end,
    maps:get(Agent, Agents, atom_to_binary(Agent));
family(#{model := Model}, Families) ->
    Name = lower(Model),
    case
        [Family || {Part, Family} <- Families ++ ?FAMILIES, binary:match(Name, Part) =/= nomatch]
    of
        [Family | _] -> Family;
        [] -> Name
    end.

lower(Text) ->
    case string:lowercase(Text) of
        Lower when is_binary(Lower) -> Lower
    end.

%% The agents and models of the two roles of a flow of that size, or of a
%% plan. One the file does not set is the `flow_roles` env, else opencode
%% writes and vibe reviews, each on its agent's own model.
-spec pair(key()) -> pair() | {error, [problem()]}.
pair(Key) ->
    case invalid_at(Key) of
        {ok, Reasons} ->
            {error, Reasons};
        none ->
            case application:get_env(shikisha, flow_pairs) of
                {ok, #{Key := #{author := Author, reviewer := Reviewer}}} ->
                    case {kept(author, Author), kept(reviewer, Reviewer)} of
                        {{ok, One}, {ok, Other}} ->
                            case family(One) =:= family(Other) of
                                true -> {error, [{pair, same_family}]};
                                false -> #{author => One, reviewer => Other}
                            end;
                        {One, Other} ->
                            {error, role_error(author, One) ++ role_error(reviewer, Other)}
                    end;
                _ ->
                    default()
            end
    end.

%% A role as `take/1` set it in the env.
kept(Role, #{agent := Agent, model := Model} = Given) when is_binary(Model) ->
    Mode =
        case Given of
            #{mode := Chosen} -> {present, Chosen};
            #{} -> absent
        end,
    check(Role, Agent, Model, Mode);
kept(_Role, _Given) ->
    {error, invalid_agent}.

role_error(_Role, {ok, _RoleMap}) ->
    [];
role_error(Role, {error, Reason}) ->
    [{Role, Reason}].

invalid_at(Key) ->
    case application:get_env(shikisha, flow_invalid) of
        {ok, #{} = Invalid} ->
            case maps:find(Key, Invalid) of
                {ok, [_ | _] = Reasons} -> {ok, Reasons};
                _ -> none
            end;
        _ ->
            none
    end.

default() ->
    Roles =
        case application:get_env(shikisha, flow_roles) of
            {ok, #{} = Given} -> Given;
            _ -> #{}
        end,
    #{author => defaulted(author, Roles), reviewer => defaulted(reviewer, Roles)}.

defaulted(Role, Roles) ->
    case entry(Role, maps:get(Role, Roles, maps:get(Role, ?ROLES))) of
        {ok, Given} -> Given;
        {error, _Reason} -> #{agent => maps:get(Role, ?ROLES), model => <<>>}
    end.

%% The agent and model of a conductor session: the file's, else vibe on its
%% own model.
-spec conductor() -> role() | {error, [problem()]}.
conductor() ->
    case invalid_at(conductor) of
        {ok, Reasons} ->
            {error, Reasons};
        none ->
            case application:get_env(shikisha, conductor) of
                {ok, Role} ->
                    case kept(conduct, Role) of
                        {ok, Conductor} -> Conductor;
                        {error, Reason} -> {error, [{conduct, Reason}]}
                    end;
                undefined ->
                    #{agent => vibe, model => <<>>}
            end
    end.

%% The operator's explicit fallback pair: none when the file sets none, the
%% pair when valid, and the named reasons when not. Only the config file
%% sets it, and the flow pairs' same-family refusal does not apply to it.
-spec fallback() -> none | {ok, pair()} | {error, [problem()]}.
fallback() ->
    case invalid_at(fallback) of
        {ok, Reasons} ->
            {error, Reasons};
        none ->
            case application:get_env(shikisha, fallback) of
                {ok, #{author := Author, reviewer := Reviewer}} ->
                    case {kept(author, Author), kept(reviewer, Reviewer)} of
                        {{ok, One}, {ok, Other}} ->
                            {ok, #{author => One, reviewer => Other}};
                        {One, Other} ->
                            {error, role_error(author, One) ++ role_error(reviewer, Other)}
                    end;
                _ ->
                    none
            end
    end.

-spec sizes() -> [size()].
sizes() ->
    [small, medium, large].

keys() ->
    [plan | sizes()].

%% A size by its name, from the closed set.
-spec sized(term()) -> {ok, size()} | error.
sized(Name) when is_atom(Name) -> sized(atom_to_binary(Name));
sized(~"small") -> {ok, small};
sized(~"medium") -> {ok, medium};
sized(~"large") -> {ok, large};
sized(_Name) -> error.

%% A role as the console and the shell print it: the agent, then the model
%% without its provider.
-spec shown(role()) -> binary().
shown(#{agent := Agent, model := <<>>}) ->
    atom_to_binary(Agent);
shown(#{agent := Agent, model := Model}) ->
    Short =
        case lists:reverse(binary:split(Model, ~"/", [global, trim_all])) of
            [Last | _] when is_binary(Last) -> Last;
            _ -> Model
        end,
    <<(atom_to_binary(Agent))/binary, ":", Short/binary>>.
