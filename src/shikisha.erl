-module(shikisha).

-export([
    start_session/1,
    stop_session/1,
    sessions/0,
    info/1,
    log/1,
    styled/1,
    send/2,
    allow/1,
    deny/1,
    deny/2,
    mode/2,
    interrupt/1,
    watch/0
]).
-export([main/1]).

-include_lib("kernel/include/logger.hrl").

-type id() :: shikisha_session:id().

-define(ATTACH_TRIES, 100).
-define(ATTACH_MS, 50).
-define(SOCKET_BYTES, 100).

-spec start_session(shikisha_fleet:opts()) -> {ok, id()} | {error, term()}.
start_session(Opts) ->
    shikisha_fleet:start(Opts).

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

-spec send(id(), binary()) -> ok | {error, atom()}.
send(Id, Text) ->
    request(Id, {send, Text}).

-spec allow(id()) -> ok | {error, atom()}.
allow(Id) ->
    request(Id, allow).

-spec deny(id()) -> ok | {error, atom()}.
deny(Id) ->
    deny(Id, ~"Denied by the operator").

-spec deny(id(), binary()) -> ok | {error, atom()}.
deny(Id, Message) ->
    request(Id, {deny, Message}).

-spec mode(id(), binary()) -> ok | {error, atom()}.
mode(Id, Mode) ->
    request(Id, {mode, Mode}).

-spec interrupt(id()) -> ok | {error, atom()}.
interrupt(Id) ->
    request(Id, interrupt).

-spec watch() -> ok.
watch() ->
    pg:join(shikisha, watchers, self()).

-spec main([string()]) -> no_return().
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
    ok = command(os:getenv("SHIKISHA_CLAUDE")),
    ok = application:set_env(shikisha, socket, socket()),
    case application:ensure_all_started(shikisha, permanent) of
        {ok, _} ->
            ok = shikisha_server:wait(),
            ok = application:stop(shikisha),
            leave(0);
        {error, Reason} ->
            ?LOG_ERROR(#{msg => daemon_failed, reason => Reason}),
            leave(1)
    end;
main(["stop"]) ->
    stop(keep);
main(["stop", "--forget"]) ->
    stop(forget);
main(_Args) ->
    io:put_chars(
        "usage: shikisha                 attach the console, starting the daemon if needed\n"
        "       shikisha daemon          run the daemon in the foreground\n"
        "       shikisha stop            stop the daemon, its sessions resume at the next start\n"
        "       shikisha stop --forget   close every session for good and stop the daemon\n"
    ),
    halt(64).

-spec stop(keep | forget) -> no_return().
stop(How) ->
    Socket = socket(),
    case shikisha_client:connect(Socket) of
        {ok, Client} ->
            Hello = shikisha_client:call(Client, {hello, shikisha_conn:version()}),
            ok = io:put_chars(stopped(How, Hello, Client));
        {error, _} ->
            ok = io:put_chars(absent(How, shikisha_store:beside(Socket)))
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

absent(keep, _File) ->
    "shikisha: no daemon is running\n";
absent(forget, File) ->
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

command(false) ->
    ok;
command(Command) ->
    application:set_env(shikisha, claude_cmd, string:lexemes(Command, " ")).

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
