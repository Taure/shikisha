-module(shikisha).

-export([
    start_session/1,
    stop_session/1,
    sessions/0,
    info/1,
    log/1,
    styled/1,
    styled/2,
    send/2,
    allow/2,
    answers/3,
    deny/2,
    deny/3,
    mode/2,
    title/2,
    renew/1,
    fresh/1,
    interrupt/1,
    watch/0,
    start_flow/1,
    flows/0,
    flow/1,
    flow_file/2,
    decide/2,
    build/1
]).
-export([main/1, await/0, reloaded/1]).

-include_lib("kernel/include/logger.hrl").

-type id() :: shikisha_session:id().

-define(ATTACH_TRIES, 100).
-define(ATTACH_MS, 50).
-define(SOCKET_BYTES, 100).
-define(ANSWER_MS, 10000).
-define(AWAIT_MS, 1000).

-spec start_session(shikisha_fleet:opts()) -> {ok, id()} | {error, term()}.
start_session(Opts) ->
    shikisha_fleet:start(Opts).

-spec start_flow(map()) -> {ok, shikisha_flow:id()} | {error, term()}.
start_flow(Opts) ->
    shikisha_flows:start(Opts).

-spec flows() -> [shikisha_flow:info()].
flows() ->
    shikisha_flows:list().

-spec flow(shikisha_flow:id()) -> shikisha_flow:info() | {error, no_flow}.
flow(Id) ->
    case shikisha_flows:pid(Id) of
        {ok, Pid} ->
            case shikisha_flow:info(Pid) of
                #{} = Info -> Info;
                {error, _} -> {error, no_flow}
            end;
        error ->
            {error, no_flow}
    end.

%% A file a flow has read, by its name.
-spec flow_file(shikisha_flow:id(), binary()) -> {ok, binary()} | {error, term()}.
flow_file(Id, Name) ->
    case shikisha_flows:pid(Id) of
        {ok, Pid} -> shikisha_flow:fetch(Pid, Name);
        error -> {error, no_flow}
    end.

-spec decide(shikisha_flow:id(), shikisha_flow:decision()) -> ok | {error, atom()}.
decide(Id, Decision) ->
    case shikisha_flows:pid(Id) of
        {ok, Pid} -> shikisha_flow:decide(Pid, Decision);
        error -> {error, no_flow}
    end.

%% Approves a plan flow at its gate and starts the build of its plan.
-spec build(shikisha_flow:id()) -> {ok, shikisha_flow:id()} | {error, term()}.
build(Id) ->
    case flow(Id) of
        #{kind := plan, state := at_gate} = Plan ->
            case decide(Id, approve) of
                ok -> start_flow(sized(Plan, #{kind => build, plan => Id}));
                {error, Reason} -> {error, Reason}
            end;
        #{kind := plan} ->
            {error, not_at_gate};
        #{} ->
            {error, not_a_plan};
        {error, Reason} ->
            {error, Reason}
    end.

%% A build is of the size its plan ended with, medium where it named none.
sized(#{size := Size}, Opts) when Size =/= none -> Opts#{size => Size};
sized(#{}, Opts) -> Opts.

-spec stop_session(id()) -> ok | {error, not_found}.
stop_session(Id) ->
    shikisha_fleet:stop(Id).

-spec sessions() -> [shikisha_session:info()].
sessions() ->
    infos().

infos() ->
    Infos = [Info || Pid <- shikisha_fleet:pids(), #{id := _} = Info <- [ask(Pid, info)]],
    lists:sort(fun(#{id := One}, #{id := Other}) -> One =< Other end, Infos).

-spec info(id()) -> shikisha_session:info() | {error, atom()}.
info(Id) ->
    request(Id, info).

-spec log(id()) -> [binary()] | {error, atom()}.
log(Id) ->
    case styled(Id) of
        {error, _} = Error -> Error;
        Lines -> [<<<<Text/binary>> || {_, Text} <- Line>> || Line <- Lines]
    end.

-spec styled(id()) -> [shikisha_screen:line()] | {error, atom()}.
styled(Id) ->
    request(Id, log).

%% The lines after the first `Since` the session wrote, and the numbers to
%% ask for the next ones with.
-spec styled(id(), non_neg_integer()) -> shikisha_session:tail() | {error, atom()}.
styled(Id, Since) ->
    request(Id, {log, Since}).

-spec send(id(), binary()) -> ok | {error, atom()}.
send(Id, Text) ->
    request(Id, {send, Text}).

%% `Request` is the id of the permission request, as `info/1` lists it under
%% `pending`. Only the oldest one is answered.
-spec allow(id(), binary()) -> ok | {error, atom()}.
allow(Id, Request) ->
    request(Id, {allow, Request}).

%% Answers the questions of a request for `AskUserQuestion`: one answer to
%% each question, keyed by the question's text. Only the oldest request is
%% answered, as with `allow/2`.
-spec answers(id(), binary(), map()) -> ok | {error, atom()}.
answers(Id, Request, Answers) ->
    request(Id, {answer, Request, Answers}).

-spec deny(id(), binary()) -> ok | {error, atom()}.
deny(Id, Request) ->
    deny(Id, Request, ~"Denied by the operator").

-spec deny(id(), binary(), binary()) -> ok | {error, atom()}.
deny(Id, Request, Message) ->
    request(Id, {deny, Request, Message}).

-spec mode(id(), binary()) -> ok | {error, atom()}.
mode(Id, Mode) ->
    request(Id, {mode, Mode}).

-spec title(id(), binary()) -> ok | {error, atom()}.
title(Id, Text) ->
    request(Id, {title, Text}).

-spec renew(id()) -> ok | {error, atom()}.
renew(Id) ->
    request(Id, renew).

-spec fresh(id()) -> ok | {error, atom()}.
fresh(Id) ->
    request(Id, fresh).

-spec interrupt(id()) -> ok | {error, atom()}.
interrupt(Id) ->
    request(Id, interrupt).

-spec watch() -> ok.
watch() ->
    pg:join(shikisha, watchers, self()).

-spec main([term()]) -> no_return().
main([]) ->
    ok = log_to_file(),
    case attach(socket()) of
        {ok, Client} ->
            ok = shikisha_tui:run(Client),
            ok = io:put_chars(farewell(shikisha_client:call(Client, sessions))),
            halt(0);
        {error, Reason} ->
            fail(Reason)
    end;
main(["daemon"]) ->
    ok = log_to_file(),
    ok = application:load(shikisha),
    ok = commands(),
    ok = models(),
    ok = shikisha_config:load(),
    ok = limits(),
    ok = application:set_env(shikisha, socket, socket()),
    ok = script(),
    case application:ensure_all_started(shikisha, permanent) of
        {ok, _} ->
            await();
        {error, Reason} ->
            ?LOG_ERROR(#{msg => daemon_failed, reason => Reason}),
            leave(1)
    end;
main(["stop"]) ->
    stop(keep);
main(["stop", "--forget"]) ->
    stop(forget);
main(["mcp", Flow]) when is_list(Flow) ->
    case [Digit || Digit <- Flow, is_integer(Digit), Digit >= $0, Digit =< $9] of
        Digits when Digits =:= Flow, Digits =/= [], length(Digits) =< 9, hd(Digits) =/= $0 ->
            ok = shikisha_mcp:serve(list_to_integer(Digits), socket()),
            halt(0);
        _ ->
            ok = io:put_chars(standard_error, shikisha_cli:usage()),
            halt(64)
    end;
main(["reload"]) ->
    Reply =
        case shikisha_client:connect(socket()) of
            {ok, Client} -> shikisha_client:call(Client, reload);
            {error, _} -> {error, no_daemon}
        end,
    case reloaded(Reply) of
        {ok, Message} -> answer(0, standard_io, line(Message));
        {error, Message} -> answer(1, standard_error, line(Message))
    end;
main(Args) ->
    case shikisha_cli:command(Args, here()) of
        {ok, Command} ->
            run(Command);
        usage ->
            ok = io:put_chars(standard_error, shikisha_cli:usage()),
            halt(64)
    end.

here() ->
    case file:get_cwd() of
        {ok, Dir} -> here(unicode:characters_to_binary(Dir));
        {error, _} -> none
    end.

here(Dir) when is_binary(Dir) -> Dir;
here(_NotText) -> none.

%% A command for a script: one request to a daemon that is already there. It
%% never starts one, and it does not wait for an answer for ever unless it is
%% a `wait` without a limit.
-spec run(shikisha_cli:command()) -> no_return().
run(Command) ->
    ok = logger:set_primary_config(level, none),
    ok = io:setopts(standard_io, [{encoding, unicode}]),
    ok = io:setopts(standard_error, [{encoding, unicode}]),
    _ = application:load(shikisha),
    Socket = socket(),
    Main = self(),
    _ = spawn_link(fun() -> Main ! {answered, asked(Command, Socket)} end),
    receive
        {answered, {fail, Reason}} -> fail(Reason);
        {answered, {ok, Output}} -> answer(0, standard_io, Output);
        {answered, {error, Message}} -> answer(1, standard_error, line(Message))
    after limit(Command) ->
        answer(1, standard_error, line(late(Command)))
    end.

limit(Command) ->
    case shikisha_cli:patience(Command) of
        default -> patience(application:get_env(shikisha, answer_ms));
        Limit -> Limit
    end.

late({wait, _Id, _Seconds}) -> ~"the session was still working";
late({flow_wait, _Id, _Seconds}) -> ~"the flow was still working";
late(_Command) -> ~"the daemon did not answer".

-spec asked(shikisha_cli:command(), file:filename_all()) ->
    {ok, iodata()} | {error, binary()} | {fail, term()}.
asked(Command, Socket) ->
    case shikisha_client:attach(Socket) of
        {ok, Client} ->
            Reply = shikisha_client:call(Client, shikisha_cli:request(Command)),
            shikisha_cli:reply(Command, Reply);
        {error, {Final, _} = Reason} when Final =:= version; Final =:= shared_directory ->
            {fail, Reason};
        {error, Reason} when Reason =:= enoent; Reason =:= econnrefused ->
            {error, ~"no daemon is running"};
        {error, Reason} ->
            Shown = shikisha_screen:safe(shikisha_screen:reason(Reason)),
            {error, <<"the daemon could not be reached: ", Shown/binary>>}
    end.

patience({ok, Ms}) when is_integer(Ms), Ms > 0 -> Ms;
patience(_Unset) -> ?ANSWER_MS.

-spec line(iodata()) -> iodata().
line(Message) ->
    [~"shikisha: ", Message, $\n].

-spec answer(0 | 1, standard_io | standard_error, iodata()) -> no_return().
answer(Status, Device, Output) ->
    ok = io:put_chars(Device, Output),
    halt(Status).

-spec stop(keep | forget) -> no_return().
stop(How) ->
    Socket = socket(),
    case shikisha_client:connect(Socket) of
        {ok, Client} ->
            Hello = shikisha_client:call(Client, {hello, shikisha_conn:version()}),
            ok = io:put_chars(stopped(How, Hello, Client));
        {error, _} ->
            ok = io:put_chars(absent(How, Socket))
    end,
    halt(0).

stopped(keep, ok, Client) ->
    case shikisha_client:call(Client, {shutdown, keep}) of
        {ok, #{saved := Kept}} when is_integer(Kept) -> saved(Kept);
        _ -> saved(0)
    end;
stopped(forget, ok, Client) ->
    _ = shikisha_client:call(Client, {shutdown, forget}),
    "shikisha: every session is closed and the daemon has stopped\n";
%% A daemon from another build. The bare request closes every session in any
%% of them: one from before sessions were saved knows nothing else.
stopped(_How, {error, _}, Client) ->
    _ = shikisha_client:call(Client, shutdown),
    "shikisha: the daemon is from another build, so its sessions were closed "
    "and it has stopped\n".

saved(0) ->
    "shikisha: the daemon has stopped\n";
saved(Open) ->
    io_lib:format(
        "shikisha: the daemon has stopped. Sessions saved: ~b, they resume when it starts "
        "again. shikisha stop --forget closes them for good.~n",
        [Open]
    ).

absent(keep, _Socket) ->
    "shikisha: no daemon is running\n";
absent(forget, Socket) ->
    File = shikisha_store:beside(Socket),
    Dir = filename:dirname(File),
    case shikisha_server:guarded(Dir) of
        ok ->
            ok = shikisha_history:forget(Socket),
            _ = file:delete(shikisha_flow_store:beside(Socket)),
            forgotten(File);
        {error, enoent} ->
            "shikisha: no daemon is running\n";
        {error, _} ->
            io_lib:format(
                "shikisha: no daemon is running, and ~ts is not a private directory of yours, "
                "so nothing was removed~n",
                [Dir]
            )
    end.

forgotten(File) ->
    case file:delete(File) of
        ok ->
            "shikisha: no daemon is running, saved sessions are forgotten\n";
        {error, enoent} ->
            "shikisha: no daemon is running\n";
        {error, Reason} ->
            io_lib:format(
                "shikisha: no daemon is running, and ~ts could not be removed: ~ts~n",
                [File, file:format_error(Reason)]
            )
    end.

%% The daemon's main process. It calls itself by its full name so that it
%% leaves the code a reload replaced.
-spec await() -> no_return().
await() ->
    case shikisha_server:wait(?AWAIT_MS) of
        ok ->
            ok = application:stop(shikisha),
            leave(0);
        timeout ->
            ?MODULE:await()
    end.

%% Where a reload reads the new build from, and every module loaded now: one
%% loaded later would come from the build this node started with.
script() ->
    {ok, Modules} = application:get_key(shikisha, modules),
    true = is_list(Modules),
    ok = code:ensure_modules_loaded([Module || Module <- Modules, is_atom(Module)]),
    try filename:absname(escript:script_name()) of
        Path -> application:set_env(shikisha, escript, Path)
    catch
        error:_ -> ok
    end.

-spec reloaded(term()) -> {ok, iodata()} | {error, iodata()}.
reloaded({ok, #{loaded := []}}) ->
    {ok, "the daemon already runs this build; it read the config file again"};
reloaded({ok, #{loaded := Modules, detached := Detached} = Reply}) when is_list(Modules) ->
    From =
        case Reply of
            #{path := Path} when is_list(Path) -> [" from ", shown(Path)];
            _ -> []
        end,
    {ok, [
        "loaded",
        [[" ", atom_to_list(Module)] || Module <- Modules, is_atom(Module)],
        From,
        ", the sessions kept running",
        [
            ". This build speaks another protocol: the attached consoles were "
            "disconnected, start them again"
         || Detached =:= true
        ]
    ]};
reloaded({error, no_daemon}) ->
    {error, "no daemon is running"};
reloaded({error, unsupported}) ->
    {error, "the running daemon is too old to reload. Run shikisha stop, then start again"};
reloaded({error, no_escript}) ->
    {error, "the daemon was not started from an escript, so there is no build to load"};
reloaded({error, reloading}) ->
    {error, "another reload is running"};
reloaded({error, crashed}) ->
    {error,
        "the reload stopped half way, see the daemon's log. Run shikisha stop, then start again"};
reloaded({error, {unreadable, Path}}) ->
    {error, [shown(Path), " is not a build of shikisha"]};
reloaded({error, {shared_build, Path}}) ->
    {error, [
        shown(Path),
        " can be written by any user, so it is not loaded. Take that away with chmod o-w"
    ]};
reloaded({error, {refused, _Why}}) ->
    {error,
        "the build cannot be loaded by this daemon. If it was built with another Erlang/OTP, "
        "run shikisha stop, then start again"};
reloaded({error, {slow, Modules}}) ->
    {error,
        io_lib:format(
            "nothing was loaded: a process of ~0p did not pause in time. "
            "Try again when the sessions are less busy",
            [Modules]
        )};
reloaded({error, {busy, Modules}}) ->
    {error,
        io_lib:format(
            "a process still runs ~0p from before the last reload. "
            "Try again in a few seconds, or run shikisha stop and start again",
            [Modules]
        )};
reloaded({error, {state, Modules}}) ->
    {error,
        io_lib:format(
            "the new code is loaded, but ~0p could not carry its state over. "
            "Run shikisha stop, then start again",
            [Modules]
        )};
reloaded(Other) ->
    {error, io_lib:format("the reload failed: ~0p", [Other])}.

%% A path the daemon sent, fit to print.
shown(Path) when is_list(Path); is_binary(Path) ->
    try unicode:characters_to_binary(Path) of
        Text when is_binary(Text) -> shikisha_screen:safe(Text);
        _ -> ~"?"
    catch
        error:badarg -> ~"?"
    end;
shown(_Path) ->
    ~"?".

log_to_file() ->
    ok = logger:remove_handler(default),
    ok = filelib:ensure_dir(log_file()),
    ok = file:change_mode(filename:dirname(log_file()), 8#700),
    logger:add_handler(default, logger_std_h, shikisha_log:file(log_file())).

-spec leave(non_neg_integer()) -> no_return().
leave(Status) ->
    _ = logger_std_h:filesync(default),
    halt(Status).

log_file() ->
    filename:join(filename:basedir(user_log, "shikisha"), "shikisha.log").

socket() ->
    Path =
        case os:getenv("SHIKISHA_SOCKET") of
            false -> filename:join([filename:basedir(user_cache, "shikisha"), "run", "sock"]);
            Given -> Given
        end,
    case unicode:characters_to_binary(Path) of
        Bytes when is_binary(Bytes), byte_size(Bytes) =< ?SOCKET_BYTES -> Path;
        _ -> fail({socket_path, Path})
    end.

attach(Path) ->
    case shikisha_client:attach(Path) of
        {ok, Client} ->
            {ok, Client};
        {error, {Final, _}} = Error when Final =:= version; Final =:= shared_directory ->
            Error;
        {error, _} ->
            ok = launch(),
            retry(Path, ?ATTACH_TRIES)
    end.

retry(Path, Tries) ->
    timer:sleep(?ATTACH_MS),
    case shikisha_client:attach(Path) of
        {ok, Client} -> {ok, Client};
        {error, {Final, _}} = Error when Final =:= version; Final =:= shared_directory -> Error;
        {error, Reason} when Tries =:= 0 -> {error, {no_daemon, Reason}};
        {error, _} -> retry(Path, Tries - 1)
    end.

launch() ->
    Erl = filename:join([code:root_dir(), "bin", "erl"]),
    Script = filename:absname(escript:script_name()),
    Args =
        ["-detached", "-noshell", "-boot", "no_dot_erlang", "-run", "escript", "start"] ++
            ["-extra", Script, "daemon"],
    Port = open_port({spawn_executable, Erl}, [{args, Args}, exit_status]),
    receive
        {Port, {exit_status, _Status}} -> ok
    end.

farewell([]) ->
    [];
farewell(Sessions) when is_list(Sessions) ->
    io_lib:format(
        "shikisha: detached, sessions still open: ~b. "
        "Run shikisha to attach again, shikisha stop --forget to close them.\r\n",
        [length(Sessions)]
    );
farewell({error, _}) ->
    "shikisha: the daemon has stopped\r\n".

-spec fail(term()) -> no_return().
fail({version, Version}) ->
    io:format(
        standard_error,
        "shikisha: the running daemon speaks protocol ~b, this console ~b. "
        "Run shikisha stop, then start again.~n",
        [Version, shikisha_conn:version()]
    ),
    halt(1);
fail({socket_path, Path}) ->
    io:format(
        standard_error,
        "shikisha: the socket path ~ts is longer than ~b bytes. "
        "Set SHIKISHA_SOCKET to a shorter one, in a directory only you can enter.~n",
        [Path, ?SOCKET_BYTES]
    ),
    halt(1);
fail({shared_directory, Dir}) ->
    io:format(
        standard_error,
        "shikisha: ~ts is open to other users. "
        "The socket has to be in a directory only you can enter (mode 700).~n",
        [Dir]
    ),
    halt(1);
fail({no_daemon, Reason}) ->
    io:format(
        standard_error,
        "shikisha: the daemon did not start (~0tp), see ~ts~n",
        [Reason, log_file()]
    ),
    halt(1).

%% What starts each agent, where the environment says so.
commands() ->
    Given = [
        {Setting, os:getenv(Name)}
     || {Setting, Name} <- [
            {claude_cmd, "SHIKISHA_CLAUDE"},
            {opencode_cmd, "SHIKISHA_OPENCODE"},
            {vibe_cmd, "SHIKISHA_VIBE"},
            {pi_cmd, "SHIKISHA_PI"}
        ]
    ],
    _ = [
        application:set_env(shikisha, Setting, string:lexemes(Command, " "))
     || {Setting, Command} <- Given, is_list(Command)
    ],
    ok.

%% The models an agent other than claude may be given, where the
%% environment lists them. None is the default: such an agent keeps its own.
models() ->
    Listed =
        #{
            Agent => shikisha_driver:listed(Text)
         || {Agent, Name} <- [
                {opencode, "SHIKISHA_OPENCODE_MODELS"},
                {vibe, "SHIKISHA_VIBE_MODELS"},
                {pi, "SHIKISHA_PI_MODELS"}
            ],
            Text <- [os:getenv(Name)],
            is_list(Text)
        },
    case map_size(Listed) of
        0 -> ok;
        _ -> application:set_env(shikisha, models, Listed)
    end.

%% The admission limits, where the environment says so. A value that is no
%% whole number keeps the limit of the build, and the log says so.
limits() ->
    _ = [
        limit(Setting, Name, os:getenv(Name), Least)
     || {Setting, Name, Least} <- [
            {max_sessions, "SHIKISHA_MAX_SESSIONS", 1},
            {min_free_mb, "SHIKISHA_MIN_FREE_MB", 0},
            {budget_usd, "SHIKISHA_BUDGET_USD", 1},
            {budget_turns, "SHIKISHA_BUDGET_TURNS", 1}
        ]
    ],
    ok.

limit(Setting, Name, Text, Least) ->
    case shikisha_admission:setting(Text, Least) of
        {ok, Value} -> application:set_env(shikisha, Setting, Value);
        unset -> ok;
        invalid -> ?LOG_WARNING(#{msg => limit_ignored, variable => Name, value => Text})
    end.

request(Id, Request) ->
    case shikisha_fleet:pid(Id) of
        {ok, Pid} -> ask(Pid, Request);
        error -> {error, not_found}
    end.

ask(Pid, Request) ->
    try
        shikisha_session:request(Pid, Request)
    catch
        exit:{_Reason, {gen_statem, call, _}} -> {error, not_found}
    end.
