-module(shikisha_reload).

-include_lib("kernel/include/file.hrl").
-include_lib("kernel/include/logger.hrl").

-export([run/0, run/1, beams/1]).

-define(FILE_MAX, (64 bsl 20)).
-define(SUSPEND_MS, 5000).

-type reason() ::
    no_escript
    | reloading
    | {unreadable, file:filename_all()}
    | {busy, [module()]}
    | {refused, term()}
    | {state, [module()]}.

%% A module, its checksum and its code.
-type found() :: {module(), binary(), binary()}.

-export_type([reason/0]).

%% Loads the modules that differ between this node and the escript the daemon
%% was started from. The path is the daemon's own: a peer never names a file.
-spec run() -> {ok, [module()]} | {error, reason()}.
run() ->
    case application:get_env(shikisha, escript) of
        {ok, Path} when is_list(Path) -> run([Char || Char <- Path, is_integer(Char)]);
        _ -> {error, no_escript}
    end.

%% One at a time. The name is the lock, and it is gone when its holder is.
-spec run(file:filename()) -> {ok, [module()]} | {error, reason()}.
run(Path) ->
    try register(?MODULE, self()) of
        true ->
            try
                load(Path)
            after
                unregister(?MODULE)
            end
    catch
        error:badarg -> {error, reloading}
    end.

load(Path) ->
    maybe
        {ok, Beams} ?= beams(Path),
        Changed = [{Module, Path, Beam} || {Module, Md5, Beam} <- Beams, Md5 =/= loaded(Module)],
        Modules = [Module || {Module, _, _} <- Changed],
        ok ?= unused(Modules),
        {ok, Prepared} ?= prepared(Changed),
        ok ?= swap(Prepared, Modules),
        _ = Modules =/= [] andalso ?LOG_NOTICE(#{msg => reloaded, modules => Modules}),
        {ok, Modules}
    end.

%% The modules of this application in an escript, and nothing else that is in
%% the archive. A file that is not such an escript gives an error, never a
%% crash.
-spec beams(file:filename()) -> {ok, [found()]} | {error, {unreadable, file:filename()}}.
beams(Path) ->
    try
        {ok, #file_info{type = regular, size = Size}} = file:read_file_info(Path),
        true = Size =< ?FILE_MAX,
        {ok, Sections} = escript:extract(Path, []),
        [Archive] = [Zip || {archive, Zip} <- Sections, is_binary(Zip)],
        {ok, Files} = zip:unzip(Archive, [memory]),
        {ok, sorted([Found || File <- Files, Found <- beam(File)])}
    catch
        error:_ -> {error, {unreadable, Path}}
    end.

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
%% them, and then asked to carry their state over.
swap(Prepared, Modules) ->
    Holders = [{Pid, Module, vsn(Module)} || Module <- Modules, Pid <- holders(Module)],
    Held = [Holder || {Pid, _, _} = Holder <- Holders, suspended(Pid)],
    try
        case code:finish_loading(Prepared) of
            ok -> carried(Held);
            {error, Why} -> {error, {refused, Why}}
        end
    after
        %% Also the ones that did not answer in time: the request to stop is
        %% still in their mailbox.
        [resumed(Pid) || {Pid, _, _} <- Holders]
    end.

carried(Held) ->
    case lists:usort([Module || {Pid, Module, Vsn} <- Held, not changed(Pid, Module, Vsn)]) of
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
