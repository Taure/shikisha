-module(shikisha_server_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

private_test() ->
    Root = temp(),
    Dir = filename:join(Root, "run"),
    ?assertEqual(ok, shikisha_server:private(Dir)),
    ?assertEqual([8#700], modes(Dir)),
    ?assertEqual(ok, shikisha_server:private(Dir)),
    ?assertEqual({ok, ["run"]}, file:list_dir(Root)),
    ok = file:change_mode(Dir, 8#755),
    ?assertEqual({error, {shared_directory, Dir}}, shikisha_server:private(Dir)),
    ok = file:del_dir_r(Root).

%% Closed to others is not enough: the directory has to be ours.
owned_test() ->
    Root = temp(),
    {ok, #file_info{uid = Uid} = Info} = file:read_link_info(Root),
    true = is_integer(Uid),
    ?assertEqual(Uid, shikisha_server:me()),
    ?assert(shikisha_server:owned(Info, Uid)),
    ?assert(shikisha_server:owned(Info, undefined)),
    ?assertNot(shikisha_server:owned(Info, Uid + 1)),
    ?assertNot(shikisha_server:owned(Info#file_info{mode = 8#40750}, Uid)),
    ?assertNot(shikisha_server:owned(Info#file_info{type = symlink}, Uid)),
    ok = file:del_dir_r(Root).

%% What stopped the directory from being made is what is answered.
private_cause_test() ->
    Root = temp(),
    ok = file:change_mode(Root, 8#500),
    try
        ?assertEqual({error, eacces}, shikisha_server:private(filename:join(Root, "run")))
    after
        file:change_mode(Root, 8#700),
        file:del_dir_r(Root)
    end.

%% A console looks at the directory while the daemon makes it. It must never
%% find it open to others, or it refuses a daemon that is only starting.
never_open_test() ->
    Root = temp(),
    Dir = filename:join(Root, "run"),
    Watcher = spawn_link(fun() -> watch(Dir, []) end),
    _ = [
        begin
            ok = shikisha_server:private(Dir),
            ok = file:del_dir(Dir)
        end
     || _ <- lists:seq(1, 300)
    ],
    Watcher ! {seen, self()},
    Seen =
        receive
            {seen, Modes} -> Modes
        after 5000 -> timeout
        end,
    ok = file:del_dir_r(Root),
    ?assertEqual([], Seen).

watch(Dir, Seen) ->
    Open = [Mode || Mode <- modes(Dir), Mode =/= 8#700],
    receive
        {seen, From} -> From ! {seen, lists:usort(Seen)}
    after 0 -> watch(Dir, Open ++ Seen)
    end.

modes(Dir) ->
    case file:read_link_info(Dir) of
        {ok, #file_info{mode = Mode}} when is_integer(Mode) -> [Mode band 8#777];
        _ -> []
    end.

temp() ->
    string:trim(os:cmd("mktemp -d /tmp/shikisha-server.XXXXXX")).
