-module(shikisha_reload).

-include_lib("kernel/include/file.hrl").
-include_lib("kernel/include/logger.hrl").

-include_lib("stdlib/include/zip.hrl").

-export([run/0, run/1, beams/1, path/0]).

-define(FILE_MAX, (64 bsl 20)).
-define(BEAMS_MAX, 256).
-define(BEAMS_BYTES, (32 bsl 20)).
-define(WORLD_WRITABLE, 8#002).
-define(SUSPEND_MS, 5000).

-type reason() ::
    no_escript
    | reloading
    | crashed
    | {unreadable, file:filename_all()}
    | {shared_build, file:filename_all()}
    | {busy, [module()]}
    | {slow, [module()]}
    | {refused, term()}
    | {state, [module()]}.

%% A module, its checksum and its code.
-type found() :: {module(), binary(), binary()}.

-export_type([reason/0]).

%% The escript the daemon was started from.
-spec path() -> file:filename() | undefined.
path() ->
    case application:get_env(shikisha, escript) of
        {ok, Path} when is_list(Path) -> [Char || Char <- Path, is_integer(Char)];
        _ -> undefined
    end.

%% Loads the modules that differ between this node and the escript the daemon
%% was started from. The path is the daemon's own: a peer never names a file.
-spec run() -> {ok, [module()]} | {error, reason()}.
run() ->
    case path() of
        Path when is_list(Path) -> run(Path);
        undefined -> {error, no_escript}
    end.

%% In a process of its own. The caller is a connection, which dies with its
%% peer or with the server, and a swap that stopped half way would leave the
%% fleet and the sessions held for good.
-spec run(file:filename()) -> {ok, [module()]} | {error, reason()}.
run(Path) ->
    Caller = self(),
    Tag = make_ref(),
    {Pid, Ref} = spawn_monitor(fun() -> Caller ! {Tag, locked(Path)} end),
    receive
        {Tag, Result} ->
            %% The lock is free again once the process is gone.
            receive
                {'DOWN', Ref, process, Pid, _} -> Result
            end;
        {'DOWN', Ref, process, Pid, _Reason} ->
            ?LOG_ERROR(#{msg => reload_crashed}),
            {error, crashed}
    end.

%% One at a time. The name is the lock, and it is gone when its holder is.
locked(Path) ->
    try register(?MODULE, self()) of
        true -> load(Path)
    catch
        error:badarg -> {error, reloading}
    end.

load(Path) ->
    maybe
        {ok, Beams} ?= beams(Path),
        New = [Found || {Module, Md5, _} = Found <- Beams, Md5 =/= loaded(Module)],
        Modules = [Module || {Module, _, _} <- New],
        ok ?= unused(Modules),
        {ok, Prepared} ?= prepared([{Module, Path, Beam} || {Module, _, Beam} <- New]),
        ok ?= swap(Prepared, Modules),
        Sums = [{Module, binary:encode_hex(Md5, lowercase)} || {Module, Md5, _} <- New],
        _ = Modules =/= [] andalso ?LOG_NOTICE(#{msg => reloaded, path => Path, modules => Sums}),
        {ok, Modules}
    end.

%% The modules of this application in an escript, and nothing else that is in
%% the archive: only they are unpacked, and only so many and so large. A file
%% that is not such an escript gives an error, never a crash, and so does one
%% that anybody may write to.
-spec beams(file:filename()) ->
    {ok, [found()]} | {error, {unreadable | shared_build, file:filename()}}.
beams(Path) ->
    try
        {ok, #file_info{type = regular, size = Size, mode = Mode}} = file:read_file_info(Path),
        true = is_integer(Size) andalso Size =< ?FILE_MAX,
        case is_integer(Mode) andalso Mode band ?WORLD_WRITABLE =:= 0 of
            true -> {ok, unpacked(Path)};
            false -> {error, {shared_build, Path}}
        end
    catch
        error:Reason ->
            ?LOG_WARNING(#{msg => build_unreadable, path => Path, error => kind(Reason)}),
            {error, {unreadable, Path}}
    end.

unpacked(Path) ->
    {ok, Sections} = escript:extract(Path, []),
    [Archive] = [Zip || {archive, Zip} <- Sections, is_binary(Zip)],
    {ok, Listed} = zip:list_dir(Archive),
    Wanted = [
        {Name, Size}
     || #zip_file{name = Name, info = #file_info{size = Size}} <- Listed,
        is_integer(Size),
        wanted(Name)
    ],
    true = length(Wanted) =< ?BEAMS_MAX,
    true = lists:sum([Size || {_, Size} <- Wanted]) =< ?BEAMS_BYTES,
    {ok, Files} = zip:unzip(Archive, [memory, {file_list, [Name || {Name, _} <- Wanted]}]),
    sorted([Found || File <- Files, Found <- beam(File)]).

wanted("shikisha/ebin/shikisha" ++ Rest) -> lists:suffix(".beam", Rest);
wanted(_Name) -> false.

kind(Reason) when is_atom(Reason) -> Reason;
kind(Reason) when is_tuple(Reason), is_atom(element(1, Reason)) -> element(1, Reason);
kind(_Reason) -> error.

%% The name in the archive has to be the module in the file: what is loaded
%% is then only ever a module of this application.
-spec beam(term()) -> [found()].
beam({"shikisha/ebin/" ++ ("shikisha" ++ _ = File), Beam}) when is_binary(Beam) ->
    case beam_lib:md5(Beam) of
        {ok, {Module, Md5}} -> [{Module, Md5, Beam} || atom_to_list(Module) ++ ".beam" =:= File];
        {error, beam_lib, _} -> []
    end;
beam(_File) ->
    [].

-spec sorted([found()]) -> [found()].
sorted(Found) ->
    [
        {Module, Md5, Beam}
     || {Module, Md5, Beam} <- lists:sort(Found), is_atom(Module), is_binary(Md5), is_binary(Beam)
    ].

loaded(Module) ->
    case code:is_loaded(Module) of
        {file, _} -> Module:module_info(md5);
        false -> none
    end.

%% A module has room for two versions. One that a process still runs from
%% before the last reload cannot make way without killing that process.
unused(Modules) ->
    case [Module || Module <- Modules, not code:soft_purge(Module)] of
        [] -> ok;
        Busy -> {error, {busy, Busy}}
    end.

prepared(Changed) ->
    case code:prepare_loading(Changed) of
        {ok, Prepared} -> {ok, Prepared};
        {error, Why} -> {error, {refused, Why}}
    end.

%% The processes that keep state are held still while the code changes under
%% them, and then asked to carry their state over. Unless every one of them
%% is held nothing is loaded: one that ran on would meet the new code with
%% the state of the old.
swap(Prepared, Modules) ->
    Holders = [{Pid, Module, vsn(Module)} || Module <- Modules, Pid <- holders(Module)],
    try
        case held(Holders, []) of
            {ok, Held} ->
                case code:finish_loading(Prepared) of
                    ok -> carried(Held);
                    {error, Why} -> {error, {refused, Why}}
                end;
            {slow, Module} ->
                ?LOG_WARNING(#{msg => reload_refused, slow => Module}),
                {error, {slow, [Module]}}
        end
    after
        %% Also the ones that did not answer in time: the request to stop is
        %% still in their mailbox. The last one held is let go first, so the
        %% fleet does not run before its sessions do.
        [resumed(Pid) || {Pid, _, _} <- lists:reverse(Holders)]
    end.

%% A process that is gone has no state to carry.
held([{Pid, Module, _} = Holder | Holders], Held) ->
    case {suspended(Pid), is_process_alive(Pid)} of
        {true, _} -> held(Holders, [Holder | Held]);
        {false, false} -> held(Holders, Held);
        {false, true} -> {slow, Module}
    end;
held([], Held) ->
    {ok, Held}.

carried(Held) ->
    Lost = [
        Module
     || {Pid, Module, Vsn} <- Held, not changed(Pid, Module, Vsn), is_process_alive(Pid)
    ],
    case lists:usort(Lost) of
        [] ->
            ok;
        Modules ->
            ?LOG_ERROR(#{msg => state_not_carried, modules => Modules}),
            {error, {state, Modules}}
    end.

holders(shikisha_session) -> shikisha_session_sup:pids();
holders(shikisha_fleet) -> named(shikisha_fleet);
holders(shikisha_server) -> named(shikisha_server);
holders(_Module) -> [].

named(Name) ->
    [Pid || Pid <- [whereis(Name)], is_pid(Pid)].

vsn(Module) ->
    case code:is_loaded(Module) of
        {file, _} -> proplists:get_value(vsn, Module:module_info(attributes));
        false -> undefined
    end.

suspended(Pid) ->
    try sys:suspend(Pid, ?SUSPEND_MS) of
        ok -> true
    catch
        exit:_ -> false
    end.

resumed(Pid) ->
    try sys:resume(Pid, ?SUSPEND_MS) of
        ok -> true
    catch
        exit:_ -> false
    end.

changed(Pid, Module, Vsn) ->
    try sys:change_code(Pid, Module, Vsn, reload, ?SUSPEND_MS) of
        ok -> true;
        {error, _} -> false
    catch
        exit:_ -> false
    end.
