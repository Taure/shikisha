-module(shikisha_pi).
-behaviour(shikisha_driver).

%% pi in RPC mode (`pi --mode rpc`): commands on stdin, one JSON object a
%% line, and on stdout the answers to them, the events of a run and the
%% dialogs of its extensions.
%%
%% pi runs every tool call it is given. shikisha starts it with an extension
%% of its own, the gate (`source/0`, written beside the socket by
%% `install/0`), which asks for each call that could change something as a
%% `confirm` titled `shikisha-gate`, the call as JSON in its message. No
%% prompt is sent until pi lists the gate's command, loaded from that file:
%% a pi without it would run everything.

-export([
    modes/1,
    follows/0,
    args/1,
    stderr/0,
    open/1,
    decode/2,
    user/2,
    allow/2,
    deny/3,
    interrupt/1,
    mode/2
]).
-export([code_change/1]).
-export([gate/0, install/0]).

-define(MODE, ~"ask").
-define(GATE, ~"shikisha-gate").
-define(ASKED_MAX, 64).
-define(KEY_BYTES, 256).
-define(TOOLS_MAX, 256).
-define(QUOTA_VETO, [
    ~B"\b401\b",
    ~B"\b403\b",
    ~B"\boauth\b",
    ~B"\bapi key\b",
    ~B"\btoken refresh\b",
    ~B"\btimeout\b",
    ~B"\bconnection refused\b",
    ~B"\bdns\b",
    ~B"\bshikisha\b"
]).
-define(QUOTA_SIGN, [~B"\b429\b", ~B"\brate_limit_exceeded\b"]).
-define(QUOTA_NOUN, [~B"\b(quota|allowance|budget|credits?)\b"]).
-define(QUOTA_VERB, [~B"\b(exceeded|exhausted|reached|depleted)\b", ~B"\bout of\b"]).

-type call() :: commands | state | {model, binary()} | prompt | abort.
-type state() :: #{
    start := shikisha_driver:start(),
    next := integer(),
    calls := #{binary() => call()},
    gated := boolean(),
    session := binary() | undefined,
    shown := binary(),
    fresh := boolean(),
    queued := [binary()],
    busy := boolean(),
    asked := #{binary() => binary()},
    tools := #{binary() => {binary(), map()}},
    last := binary() | none,
    tokens := non_neg_integer(),
    cost := number(),
    unmodelled := boolean(),
    quota := boolean()
}.
-type step() :: {[shikisha_proto:event()], iodata(), state()}.

-export_type([state/0]).

%% pi has no modes. The gate asks for every call that could change
%% something, and that is the one mode a session of pi is in.
-spec modes(shikisha_driver:agent()) -> [binary()].
modes(_Agent) ->
    [?MODE].

-spec follows() -> false.
follows() ->
    false.

%% A conversation is taken up again by its id. pi starts a new one under
%% that id when it no longer has it, which `fresh` tells once it is open.
-spec args(shikisha_driver:start()) -> [string()].
args(#{args := Args} = Start) ->
    ["--mode", "rpc", "-e", gated(gate()) | boxed(maps:get(box, Start, none))] ++
        resumed(Start) ++ Args.

%% The box the gate runs `bash` in and the calls it lets through there, as
%% the daemon worked them out when the CLI was spawned. Without it the gate
%% asks for every call.
boxed(none) ->
    [];
boxed(#{command := Command, allow := Allow, cwd := Cwd}) ->
    Json = json:encode(#{
        command => [utf8(Arg) || Arg <- Command],
        allow => [Kind || Kind <- Allow, is_binary(Kind)],
        cwd => utf8(Cwd)
    }),
    case unicode:characters_to_list(iolist_to_binary(Json)) of
        Arg when is_list(Arg) -> ["--shikisha-box", Arg]
    end.

utf8(String) ->
    case unicode:characters_to_binary(String) of
        Text when is_binary(Text) -> Text
    end.

gated(Path) when is_binary(Path) -> unicode:characters_to_list(Path);
gated(undefined) -> "/nonexistent/shikisha-gate.ts".

resumed(#{session_id := Session}) when is_binary(Session) ->
    ["--session-id", binary_to_list(Session)];
resumed(#{}) ->
    [].

%% What pi writes to stderr is its own log, warnings about models and
%% sessions among it.
-spec stderr() -> apart.
stderr() ->
    apart.

-spec open(shikisha_driver:start()) -> {iodata(), state()}.
open(Start) ->
    opening(#{
        start => Start,
        next => 1,
        calls => #{},
        gated => false,
        session => undefined,
        shown => ~"pi",
        fresh => false,
        queued => [],
        busy => false,
        asked => #{},
        tools => #{},
        last => none,
        tokens => 0,
        cost => 0,
        unmodelled => false,
        quota => false
    }).

%% Whether the gate is loaded and what session pi is in, both before any
%% prompt goes.
opening(State) ->
    {Commands, Asked} = command(commands, #{type => get_commands}, State),
    {Stated, Both} = command(state, #{type => get_state}, Asked),
    {[Commands, Stated], Both}.

-spec decode(binary(), state()) -> step().
decode(Line, State) ->
    try json:decode(Line) of
        #{~"type" := Type} = Json when is_binary(Type) -> record(Type, Json, State);
        _ -> {[{noise, shikisha_proto:noise(Line)}], [], State}
    catch
        error:_ -> {[{noise, shikisha_proto:noise(Line)}], [], State}
    end.

%% A session that never opened is asked again from the start, so that the
%% operator reads why not each time they try.
-spec user(binary(), state()) -> {iodata(), state()}.
user(Text, #{queued := Queued} = State) ->
    case State#{queued := Queued ++ [Text]} of
        #{session := undefined, calls := Calls} = Shut when map_size(Calls) =:= 0 ->
            opening(Shut);
        Waiting ->
            sent(Waiting)
    end.

-spec allow(shikisha_proto:permission(), state()) -> {iodata(), state()}.
allow(#{id := Key}, State) ->
    answer(Key, #{confirmed => true}, State).

%% The gate tells pi that the operator did not allow the call. A confirm has
%% no place for the reason.
-spec deny(shikisha_proto:permission(), binary(), state()) -> {iodata(), state()}.
deny(#{id := Key}, _Message, State) ->
    answer(Key, #{confirmed => false}, State).

answer(Key, Answer, #{asked := Asked} = State) ->
    case Asked of
        #{Key := Id} ->
            {responded(Id, Answer), State#{asked := maps:remove(Key, Asked), last := none}};
        #{} ->
            {[], State}
    end.

%% The requests that wait are cancelled first, then the run: the gate holds
%% its call until it has an answer.
-spec interrupt(state()) -> step().
interrupt(#{busy := false, queued := [_ | _]} = State) ->
    {[stopped(~"cancelled", State)], [], State#{queued := []}};
interrupt(#{busy := true, asked := Asked} = State) ->
    Closed = closed(Asked),
    Cancelled = [responded(Id, #{cancelled => true}) || Id <- maps:values(Asked)],
    {Abort, Aborting} = command(abort, #{type => abort}, State#{asked := #{}, quota := false}),
    {Closed, [Cancelled, Abort], Aborting};
interrupt(State) ->
    {[], [], State}.

%% The requests of a run that are no longer open, oldest first.
-spec closed(#{binary() => binary()}) -> [shikisha_proto:event()].
closed(Asked) ->
    [{cancel, Key} || Key <- lists:sort(maps:keys(Asked)), is_binary(Key)].

-spec mode(binary(), state()) -> {iodata(), state()}.
mode(_Mode, State) ->
    {[], State}.

%% A state from before quota exhaustion was decoded keeps no flag.
-spec code_change(state() | map()) -> state().
code_change(#{} = State) ->
    quotaed(State).

quotaed(#{quota := _} = State) -> State;
quotaed(#{} = State) -> State#{quota => false}.

%% Where the gate is written: beside the socket, in its private directory,
%% or where the `pi_gate` env says. Without either there is none, and pi is
%% not started.
-spec gate() -> binary() | undefined.
gate() ->
    case {application:get_env(shikisha, pi_gate), application:get_env(shikisha, socket)} of
        {{ok, Path}, _} -> path(Path);
        {undefined, {ok, Socket}} -> with(path(Socket), ~".pi-gate.ts");
        {undefined, undefined} -> undefined
    end.

path(Path) when is_binary(Path) -> Path;
path(Path) when is_list(Path) ->
    case unicode:characters_to_binary(Path) of
        Binary when is_binary(Binary) -> Binary;
        _ -> undefined
    end;
path(_Path) ->
    undefined.

with(undefined, _Suffix) -> undefined;
with(Path, Suffix) -> <<Path/binary, Suffix/binary>>.

%% The gate as this build has it, written where `gate/0` says unless it is
%% there already. Written under another name and renamed, so that pi never
%% loads half of it.
-spec install() -> ok | {error, term()}.
install() ->
    case gate() of
        undefined -> {error, no_gate};
        Path -> installed(Path, source())
    end.

installed(Path, Text) ->
    case file:read_file(Path) of
        {ok, Text} -> ok;
        _ -> written(Path, Text)
    end.

written(Path, Text) ->
    Hidden = <<Path/binary, ".", (list_to_binary(os:getpid()))/binary>>,
    maybe
        ok ?= file:write_file(Hidden, Text, [exclusive]),
        ok ?= file:change_mode(Hidden, 8#600),
        ok ?= file:rename(Hidden, Path)
    else
        {error, Reason} ->
            _ = file:delete(Hidden),
            {error, Reason}
    end.

%% The gate itself, a pi extension in TypeScript.
-spec source() -> binary().
source() ->
    ~"""
    // shikisha's permission gate for pi. pi runs every tool call it is given;
    // with this extension loaded, a call that could change something waits for
    // the operator. shikisha starts pi with `-e` this file and sends no
    // prompt until pi lists the `shikisha-gate` command.
    //
    // read, grep, find and ls run inside the working directory without asking.
    // Everything else, and those four outside it, is asked over RPC as a
    // `confirm` titled `shikisha-gate`, its message the call as JSON.
    //
    // When shikisha gives `--shikisha-box`, `bash`, `write` and `edit` run in
    // that box (bwrap, no network, only the working directory written), and
    // the calls the operator's standing order names run without asking:
    // `bash`, and `edit` or `write` inside the working directory but for files
    // that load by themselves later. Without the flag, or when those tools are
    // not this file's own, nothing runs unasked. The three run one at a time,
    // so that no call changes the directory while another is checked.

    import { spawn } from "node:child_process";
    import { constants, realpathSync } from "node:fs";
    import { access, mkdir, readFile, writeFile } from "node:fs/promises";
    import { basename, dirname, isAbsolute, join, relative, resolve, sep } from "node:path";
    import { fileURLToPath } from "node:url";
    import { createBashTool, createEditTool, createWriteTool, type ExtensionAPI } from "@earendil-works/pi-coding-agent";

    const LOOKING = new Set(["read", "grep", "find", "ls"]);
    const EDITING = new Set(["edit", "write"]);
    const GATED = new Set(["bash", "edit", "write"]);
    const LOADED = [
    	".pi", ".claude", ".vibe", ".opencode", ".git", ".envrc", ".mise.toml", "mise.toml",
    	".tool-versions", ".mcp.json", "opencode.json", "rebar.config.script", "_build",
    ];
    const ME = fileURLToPath(import.meta.url);

    type Box = { command: string[]; allow: string[]; cwd: string };

    // The path with every link followed, as far as it exists.
    function real(path: string): string {
    	try {
    		return realpathSync(path);
    	} catch {
    		const parent = dirname(path);
    		return parent === path ? path : join(real(parent), basename(path));
    	}
    }

    function rest(cwd: string, given: unknown): string | undefined {
    	const path = given === undefined ? "." : given;
    	// pi reads `~` and a `file:` URL as paths of their own; they always ask.
    	if (typeof path !== "string" || path.startsWith("~") || /^file:/i.test(path)) return undefined;
    	const part = relative(real(cwd), real(resolve(cwd, path)));
    	return part.startsWith("..") || isAbsolute(part) ? undefined : part;
    }

    function inside(cwd: string, given: unknown): boolean {
    	return rest(cwd, given) !== undefined;
    }

    function loaded(part: string): boolean {
    	return part.split(sep).some((name) => LOADED.includes(name));
    }

    function quoted(arg: string): string {
    	return "'" + arg.replace(/'/g, "'\\''") + "'";
    }

    function boxed(given: unknown): Box | undefined {
    	if (typeof given !== "string" || given === "") return undefined;
    	try {
    		const box = JSON.parse(given);
    		const strings = (list: unknown) => Array.isArray(list) && list.every((x) => typeof x === "string");
    		if (strings(box.command) && box.command.length > 0 && strings(box.allow) && typeof box.cwd === "string") return box;
    	} catch {}
    	return undefined;
    }

    // A file operation run by /bin/sh in the box, the path as its one
    // argument. Exit status 2 is a path that names nothing.
    function run(box: Box, script: string, path: string, input = ""): Promise<Buffer> {
    	return new Promise((done, fail) => {
    		const [bwrap, ...args] = box.command;
    		const child = spawn(bwrap, [...args, "--", "/bin/sh", "-c", script, "sh", path]);
    		const out: Buffer[] = [];
    		const err: Buffer[] = [];
    		child.stdout.on("data", (chunk: Buffer) => out.push(chunk));
    		child.stderr.on("data", (chunk: Buffer) => err.push(chunk));
    		child.on("error", fail);
    		child.on("close", (status: number | null) => {
    			if (status === 0) return done(Buffer.concat(out));
    			const error = new Error(Buffer.concat(err).toString().trim() || `could not reach ${path}`);
    			fail(Object.assign(error, { code: status === 2 ? "ENOENT" : "EACCES" }));
    		});
    		child.stdin.end(input);
    	});
    }

    export default function (pi: ExtensionAPI) {
    	let box: Box | undefined;

    	const written = (path: string, content: string) =>
    		box ? run(box, 'cat > "$1"', path, content).then(() => {}) : writeFile(path, content, "utf-8");
    	const writing = {
    		writeFile: written,
    		mkdir: (dir: string) => (box ? run(box, 'mkdir -p -- "$1"', dir).then(() => {}) : mkdir(dir, { recursive: true }).then(() => {})),
    	};
    	const editing = {
    		readFile: (path: string) => (box ? run(box, 'cat -- "$1"', path) : readFile(path)),
    		writeFile: written,
    		access: (path: string) =>
    			box
    				? run(box, 'test -e "$1" || exit 2; test -r "$1" && test -w "$1"', path).then(() => {})
    				: access(path, constants.R_OK | constants.W_OK),
    	};

    	pi.registerFlag("shikisha-box", {
    		description: "The box shikisha runs bash, write and edit in, and the calls it lets through there",
    		type: "string",
    		default: "",
    	});

    	pi.registerCommand("shikisha-gate", {
    		description: "shikisha asks the operator before a call that could change something",
    		handler: async () => {},
    	});

    	pi.registerTool({
    		...createBashTool(process.cwd(), {
    			spawnHook: ({ command, cwd, env }) => ({
    				command: box ? [...box.command, "--", "/bin/bash", "-c", command].map(quoted).join(" ") : command,
    				cwd,
    				env,
    			}),
    		}),
    		executionMode: "sequential",
    	});
    	pi.registerTool({ ...createWriteTool(process.cwd(), { operations: writing }), executionMode: "sequential" });
    	pi.registerTool({ ...createEditTool(process.cwd(), { operations: editing }), executionMode: "sequential" });

    	pi.on("session_start", () => {
    		const ours = pi.getAllTools().filter((tool) => GATED.has(tool.name));
    		const own = ours.length === GATED.size && ours.every((tool) => tool.sourceInfo?.path === ME);
    		box = own ? boxed(pi.getFlag("shikisha-box")) : undefined;
    	});

    	pi.on("tool_call", async (event, ctx) => {
    		const input = event.input as Record<string, unknown>;
    		if (LOOKING.has(event.toolName) && inside(ctx.cwd, input.path)) return undefined;
    		if (box && box.cwd === real(ctx.cwd)) {
    			if (event.toolName === "bash" && box.allow.includes("bash")) return undefined;
    			const part = EDITING.has(event.toolName) ? rest(ctx.cwd, input.path) : undefined;
    			if (part !== undefined && part !== "" && !loaded(part) && box.allow.includes("edit")) return undefined;
    		}
    		if (ctx.mode !== "rpc") return { block: true, reason: "Only shikisha can allow this call." };
    		const call = JSON.stringify({ tool: event.toolName, input });
    		if (await ctx.ui.confirm("shikisha-gate", call)) return undefined;
    		return { block: true, reason: "The operator did not allow this call." };
    	});
    }
    """.

command(Kind, Command, #{next := Next, calls := Calls} = State) ->
    Id = integer_to_binary(Next),
    {line(Command#{id => Id}), State#{next := Next + 1, calls := Calls#{Id => Kind}}}.

%% A prompt waits for the model that was asked for: it does not run on a
%% model the operator did not pick. A model pi refused is asked for again
%% before the next prompt.
sent(#{session := Session, busy := false, queued := [Text | Rest], calls := Calls} = State) when
    is_binary(Session)
->
    case [Kind || {model, _} = Kind <- maps:values(Calls)] of
        [] ->
            case State of
                #{unmodelled := true} ->
                    modelled(State);
                #{} ->
                    command(prompt, #{type => prompt, message => Text}, State#{
                        queued := Rest, busy := true, quota := false
                    })
            end;
        [_ | _] ->
            {[], State}
    end;
sent(State) ->
    {[], State}.

%% The model picked, as pi names it: `provider/id`.
%% One without a provider is asked for as it is, and pi refuses it.
modelled(#{start := #{model := Model}} = State) ->
    {Provider, Id} =
        case binary:split(Model, ~"/") of
            [Named, Rest] when Named =/= <<>>, Rest =/= <<>> -> {Named, Rest};
            _ -> {<<>>, Model}
        end,
    command({model, Model}, #{type => set_model, provider => Provider, modelId => Id}, State).

-spec record(binary(), map(), state()) -> step().
record(~"response", #{~"id" := Id} = Json, #{calls := Calls} = State) when is_map_key(Id, Calls) ->
    #{Id := Kind} = Calls,
    Answered = State#{calls := maps:remove(Id, Calls)},
    case Json of
        #{~"success" := true} -> result(Kind, maps:get(~"data", Json, #{}), Answered);
        #{} -> failed(Kind, reason(Json), flagged_call(Kind, Json, Answered))
    end;
record(~"response", #{~"success" := false} = Json, State) ->
    {[{noise, reason(Json)}], [], State};
record(~"extension_ui_request", Json, State) ->
    dialog(Json, State);
record(Type, Json, #{busy := true} = State) ->
    event(Type, Json, State);
record(_Type, _Json, State) ->
    {[], [], State}.

-spec result(call(), term(), state()) -> step().
result(commands, #{~"commands" := Commands}, State) when is_list(Commands) ->
    opened(State#{gated := lists:any(fun gating/1, Commands)});
result(commands, _Data, State) ->
    opened(State);
result(state, #{~"sessionId" := Id} = Data, #{start := Start} = State) ->
    case shikisha_store:argument(Id) of
        true when is_binary(Id) ->
            Fresh =
                is_binary(maps:get(session_id, Start)) andalso
                    maps:get(~"messageCount", Data, 0) =:= 0,
            opened(State#{session := Id, shown := shown(Data), fresh := Fresh});
        _ ->
            failed(state, ~"pi named no session that can be kept", State)
    end;
result(state, _Data, State) ->
    failed(state, ~"pi named no session that can be kept", State);
result({model, Model}, _Data, State) ->
    {Out, Sent} = sent(State#{unmodelled := false}),
    {[{model, Model}], Out, Sent};
result(prompt, #{~"disposition" := ~"handled"}, State) ->
    ended(true, ~"handled", State);
result(prompt, _Data, State) ->
    {[], [], State};
result(abort, _Data, State) ->
    {[], [], State}.

%% The gate is the command it registers, from the file shikisha wrote.
gating(#{~"name" := ?GATE, ~"source" := ~"extension", ~"sourceInfo" := #{~"path" := Path}}) ->
    Path =:= gate();
gating(_Command) ->
    false.

%% Open once both the commands and the state are in, and only with the gate.
opened(#{calls := Calls} = State) when map_size(Calls) > 0 ->
    {[], [], State};
opened(#{gated := false} = State) ->
    failed(commands, ~"the permission gate did not load, pi was given no prompt", State);
opened(#{session := undefined} = State) ->
    {[], [], State};
opened(#{session := Session, shown := Shown, fresh := Fresh, start := Start} = State) ->
    Init = {init, Session, Shown, ?MODE},
    Note = [{noise, ~"pi did not have the conversation, this is a new one"} || Fresh],
    {Picked, Modelled} =
        case Start of
            #{model := Model} when is_binary(Model), Model =/= <<>>, Model =/= Shown ->
                modelled(State#{unmodelled := true});
            #{} ->
                {[], State}
        end,
    {Out, Sent} = sent(Modelled),
    {[Init | Note], [Picked, Out], Sent}.

shown(#{~"model" := #{~"provider" := Provider, ~"id" := Id}}) when
    is_binary(Provider), is_binary(Id), Provider =/= ~"unknown"
->
    Model = <<Provider/binary, "/", Id/binary>>,
    case shikisha_driver:named(Model) of
        true -> Model;
        false -> ~"pi"
    end;
shown(_Data) ->
    ~"pi".

-spec failed(call(), binary(), state()) -> step().
failed(prompt, Reason, State) ->
    ended(false, Reason, State);
%% A model pi would not switch to leaves the prompts that waited unsent:
%% they would run on a model nobody picked.
failed({model, _Model}, Reason, #{busy := false, queued := [_ | _]} = State) ->
    {[stopped(unmodelled(Reason), State)], [], State#{queued := [], unmodelled := true}};
failed({model, _Model}, Reason, State) ->
    {[{noise, unmodelled(Reason)}], [], State#{queued := [], unmodelled := true}};
failed(abort, Reason, State) ->
    {[{noise, Reason}], [], State};
failed(_Opening, Reason, State) ->
    {[stopped(Reason, State)], [], State#{session := undefined, queued := [], busy := false}}.

%% A refused prompt flags quota on its raw error, not on the brief shown.
-spec flagged_call(call(), map(), state()) -> state().
flagged_call(prompt, #{~"error" := Error}, State) when is_binary(Error) ->
    flagged(Error, State);
flagged_call(_Kind, _Json, State) ->
    State.

unmodelled(Reason) ->
    <<"pi did not change its model: ", Reason/binary>>.

reason(#{~"error" := Error}) when is_binary(Error), Error =/= <<>> -> shikisha_proto:brief(Error);
reason(_Json) -> ~"error".

%% The end of prompts that never became a turn.
stopped(Reason, #{cost := Cost}) ->
    {result, #{ok => false, cost => Cost, turns => 0, queued => 0, reason => Reason}}.

%% A run is over when pi says it will not go on by itself. What it still
%% asked for is no longer open.
ended(Ok, Reason, #{asked := Asked, tokens := Tokens, cost := Cost, quota := Quota} = State) ->
    Closed = closed(Asked),
    Quiet = State#{
        busy := false, asked := #{}, tools := #{}, last := none, tokens := 0, quota := false
    },
    #{queued := Queued} = Quiet,
    Ended =
        {result,
            quota_result(Ok, Quota, #{
                ok => Ok,
                cost => Cost,
                turns => 1,
                queued => length(Queued),
                reason => Reason,
                tokens => Tokens
            })},
    {Out, Sent} = sent(Quiet),
    {Closed ++ [Ended], Out, Sent}.

%% Quota exhaustion rides only on a turn that failed.
quota_result(false, true, Result) ->
    Result#{quota => true};
quota_result(_Ok, _Quota, Result) ->
    Result.

-spec event(binary(), map(), state()) -> step().
event(~"message_end", #{~"message" := #{~"role" := ~"assistant"} = Message}, State) ->
    said(Message, spent(Message, State));
event(~"tool_execution_start", #{~"toolCallId" := Call, ~"toolName" := Tool} = Json, State) when
    is_binary(Call), is_binary(Tool)
->
    Input =
        case Json of
            #{~"args" := #{} = Args} -> Args;
            #{} -> #{}
        end,
    Name = shikisha_proto:brief(Tool),
    #{tools := Tools} = State,
    Room =
        case map_size(Tools) >= ?TOOLS_MAX of
            true -> #{};
            false -> Tools
        end,
    Known = State#{tools := Room#{Call => {Name, Input}}, last := binary:copy(Call)},
    {[{log, [shikisha_proto:called(Name, Input)]}], [], Known};
event(~"tool_execution_end", #{~"toolCallId" := Call} = Json, #{tools := Tools} = State) when
    is_binary(Call)
->
    Named = maps:get(Call, Tools, none),
    Out = text(maps:get(~"result", Json, #{})),
    Error = maps:get(~"isError", Json, false) =:= true,
    Lines = outcome(Error, Out, name(Named, maps:get(last, State) =/= Call)),
    {[{log, Lines}], [], State#{tools := maps:remove(Call, Tools), last := binary:copy(Call)}};
event(~"agent_settled", Json, State) ->
    case maps:get(~"aborted", Json, false) of
        true -> ended(false, ~"cancelled", State);
        _ -> ended(true, ~"end_turn", State)
    end;
event(~"auto_retry_start", #{~"errorMessage" := Error}, State) when is_binary(Error) ->
    {[{noise, <<"pi tries again: ", (shikisha_proto:brief(Error))/binary>>}], [], State};
event(~"auto_retry_end", #{~"success" := false} = Json, State) ->
    Final = maps:get(~"finalError", Json, ~""),
    Reason = reason(#{~"error" => Final}),
    {[{noise, <<"pi gave up: ", Reason/binary>>}], [], flagged(Final, State)};
event(~"compaction_start", _Json, State) ->
    {[{noise, ~"pi compacts the conversation"}], [], State};
event(~"extension_error", #{~"error" := Error}, State) when is_binary(Error) ->
    {[{noise, <<"an extension of pi failed: ", (shikisha_proto:brief(Error))/binary>>}], [], State};
event(_Type, _Json, State) ->
    {[], [], State}.

%% What the message cost and the tokens it took, as pi counts them.
spent(#{~"usage" := #{} = Usage}, #{tokens := Tokens, cost := Cost} = State) ->
    Total = shikisha_proto:count(maps:get(~"totalTokens", Usage, 0)),
    Money =
        case Usage of
            #{~"cost" := #{~"total" := Amount}} -> shikisha_proto:cost(Amount);
            #{} -> 0
        end,
    State#{
        tokens := shikisha_proto:count(Tokens + Total), cost := shikisha_proto:cost(Cost + Money)
    };
spent(_Message, State) ->
    State.

said(#{~"content" := Content} = Message, State) when is_list(Content) ->
    Text = iolist_to_binary(
        joined(~"\n\n", [
            Words
         || #{~"type" := ~"text", ~"text" := Words} <- Content, is_binary(Words), Words =/= <<>>
        ])
    ),
    Said = [{log, shikisha_proto:said(Text)} || Text =/= <<>>],
    {Said ++ failure(Message), [], flagged_message(Message, State#{last := none})};
said(Message, State) ->
    {failure(Message), [], flagged_message(Message, State)}.

failure(#{~"stopReason" := ~"error", ~"errorMessage" := Error}) when is_binary(Error) ->
    [{noise, shikisha_proto:brief(Error)}];
failure(_Message) ->
    [].

%% A turn that ends in an error says why; quota exhaustion in that text is
%% flagged on the result the turn ends with.
flagged_message(#{~"stopReason" := ~"error", ~"errorMessage" := Error}, State) when
    is_binary(Error)
->
    flagged(Error, State);
flagged_message(_Message, State) ->
    State.

%% Only the text of a failure that ends a turn flags quota: a retry pi
%% recovers from, or an error that is not the turn's own, says nothing
%% about the operator's quota.
flagged(Text, #{quota := Quota} = State) when is_binary(Text) ->
    State#{quota := Quota orelse quota_text(Text)};
flagged(_Text, State) ->
    State.

%% Whether a failure's text says the operator's quota is exhausted, and not
%% something else that only looks like it.
quota_text(Text) when is_binary(Text) ->
    not matches(Text, ?QUOTA_VETO) andalso
        (matches(Text, ?QUOTA_SIGN) orelse
            (matches(Text, ?QUOTA_NOUN) andalso matches(Text, ?QUOTA_VERB))).

-spec matches(binary(), [binary()]) -> boolean().
matches(_Text, []) ->
    false;
matches(Text, [Pattern | Rest]) ->
    re:run(Text, Pattern, [caseless, {capture, none}]) =:= match orelse matches(Text, Rest).

-spec joined(binary(), [binary()]) -> iodata().
joined(Between, [First | Rest]) -> [First | [[Between, Next] || Next <- Rest]];
joined(_Between, []) -> [].

text(#{~"content" := Content}) when is_list(Content) ->
    iolist_to_binary(
        joined(~"\n", [Text || #{~"type" := ~"text", ~"text" := Text} <- Content, is_binary(Text)])
    );
text(_Result) ->
    <<>>.

%% The call an outcome is of, where it is not the line above.
name({Tool, Input}, true) ->
    case shikisha_proto:summary(Input) of
        <<>> -> <<Tool/binary, ": ">>;
        Summary -> <<Tool/binary, " ", Summary/binary, ": ">>
    end;
name(_Named, _Apart) ->
    <<>>.

outcome(true, Out, Name) ->
    [
        [{[red], <<"  ⎿ "/utf8, Name/binary, "error: ", (shikisha_proto:brief(Out))/binary>>}]
        | shikisha_proto:gave(Out, [red])
    ];
outcome(false, <<>>, _Name) ->
    [];
outcome(false, Out, Name) ->
    [
        [{[dim], <<"  ⎿ "/utf8, Name/binary, (shikisha_proto:brief(Out))/binary>>}]
        | shikisha_proto:gave(Out, [dim])
    ].

%% A dialog of an extension. The gate's confirm, while a prompt is at work,
%% is a request for permission; every other dialog is cancelled, since
%% nothing may wait forever. Nothing is ever granted here.
%%
%% pi picks the id of a dialog, so the name an operator answers by is made
%% here and never used twice. The id goes back as it came.
-spec dialog(map(), state()) -> step().
dialog(#{~"id" := Id, ~"method" := Method} = Json, #{asked := Asked} = State) when
    Method =:= ~"confirm"; Method =:= ~"select"; Method =:= ~"input"; Method =:= ~"editor"
->
    Open = [Key || Key := Same <- Asked, Same =:= Id],
    case {State, answerable(Id), call(Json)} of
        {#{busy := true}, true, {Tool, Input}} when Open =:= [], map_size(Asked) < ?ASKED_MAX ->
            Key = integer_to_binary(erlang:unique_integer([positive, monotonic])),
            Request = shikisha_proto:asked(Key, Tool, Input),
            {[Request], [], State#{asked := Asked#{Key => binary:copy(Id)}, last := none}};
        {_, true, _} ->
            %% An answer to an id that is open twice is the answer to both.
            Closed = [{cancel, Key} || Key <- Open],
            Refused =
                {noise,
                    ~"an extension of pi asked for something no operator answers here, cancelled"},
            {Closed ++ [Refused], responded(Id, #{cancelled => true}), State#{
                asked := maps:without(Open, Asked)
            }};
        {_, false, _} ->
            {[{noise, ~"an extension of pi asked without an id that can be answered"}], [], State}
    end;
dialog(#{~"method" := ~"notify", ~"message" := Message}, State) when is_binary(Message) ->
    {[{noise, shikisha_proto:brief(Message)}], [], State};
dialog(_Json, State) ->
    {[], [], State}.

call(#{~"method" := ~"confirm", ~"title" := ?GATE, ~"message" := Message}) when
    is_binary(Message)
->
    try json:decode(Message) of
        #{~"tool" := Tool, ~"input" := #{} = Input} when
            is_binary(Tool), Tool =/= <<>>, byte_size(Tool) =< ?KEY_BYTES
        ->
            {shikisha_proto:brief(Tool), Input};
        _ ->
            none
    catch
        error:_ -> none
    end;
call(_Json) ->
    none.

answerable(Id) when is_binary(Id) -> Id =/= <<>> andalso byte_size(Id) =< ?KEY_BYTES;
answerable(_Id) -> false.

responded(Id, Answer) ->
    line(Answer#{type => extension_ui_response, id => Id}).

line(Json) ->
    [json:encode(Json), $\n].
