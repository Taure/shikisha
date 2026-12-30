-module(shikisha_flow_file).

-include_lib("kernel/include/file.hrl").

-export([
    dir/2, home/1, root/0, owned/1, keep/3, path/2, read/1, written/1, event/2, sha256/1, exclude/1
]).

-define(FILE_MAX, 1048576).
-define(SMALL_MAX, 4096).
-define(IGNORED, ~".shikisha/").

-type refusal() :: missing | not_regular | too_big | not_text.

-export_type([refusal/0]).

%% A new directory for flow `Id` under `.shikisha/flows` of `Cwd`, named by
%% the time as well, so that a flow of a later daemon with the same id gets
%% a directory of its own. An agent may write `Cwd`, so each part is made
%% or found as a directory, never followed as a link, and the path has no
%% link in it: what is read from it later is read from there.
-spec dir(binary(), pos_integer()) -> {ok, binary()} | {error, term()}.
dir(Cwd, Id) ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:universal_time(),
    Name = iolist_to_binary(
        io_lib:format("~4..0B~2..0B~2..0B-~2..0B~2..0B~2..0B-~B", [Y, Mo, D, H, Mi, S, Id])
    ),
    maybe
        {ok, Top} ?= canonical(Cwd),
        made(Top, [~".shikisha", ~"flows", Name])
    end.

made(Dir, []) ->
    {ok, Dir};
made(Dir, [Part | Parts]) ->
    Next = joined([Dir, Part]),
    case file:read_link_info(Next) of
        {ok, #file_info{type = directory}} ->
            made(Next, Parts);
        {ok, #file_info{}} ->
            {error, not_a_directory};
        {error, enoent} ->
            case file:make_dir(Next) of
                ok -> made(Next, Parts);
                {error, Reason} -> {error, Reason}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

canonical(Path) ->
    maybe
        [$/ | _] = Chars ?= unicode:characters_to_list(Path),
        {ok, Real} ?= shikisha_sandbox:real(Chars),
        <<_/binary>> = Canonical ?= unicode:characters_to_binary(Real),
        {ok, Canonical}
    else
        _ -> {error, no_path}
    end.

%% The flow's own directory, beside no worktree: what the daemon writes and
%% what it kept of an agent's files go there, where no box writes, named as
%% the flow's directory `Dir` in the worktree is. Its path has no link in
%% it, so that a box mounts it where the flow's prompts name it.
-spec home(binary()) -> {ok, binary()} | {error, term()}.
home(Dir) ->
    Flows = joined([root(), ~"flows"]),
    Home = joined([Flows, filename:basename(Dir)]),
    maybe
        ok ?= filelib:ensure_path(Home),
        ok ?= private([root(), Flows, Home]),
        {ok, Path} ?= canonical(Home),
        {ok, Path}
    else
        _ -> {error, no_home}
    end.

%% Whether `Home` is one of the flows' own directories: a path with no link
%% in it, under the data directory's `flows`.
-spec owned(binary()) -> boolean().
owned(Home) ->
    case {canonical(Home), canonical(joined([root(), ~"flows"]))} of
        {{ok, Home}, {ok, Flows}} -> filename:dirname(Home) =:= Flows;
        _ -> false
    end.

private([Dir | Dirs]) ->
    case file:change_mode(Dir, 8#700) of
        ok -> private(Dirs);
        {error, Reason} -> {error, Reason}
    end;
private([]) ->
    ok.

%% Where shikisha keeps the flows' own directories: `data_dir` where it
%% is set, as tests set it, else the user's data directory.
-spec root() -> binary().
root() ->
    case application:get_env(shikisha, data_dir) of
        {ok, Dir} when is_binary(Dir) ->
            Dir;
        _ ->
            case unicode:characters_to_binary(filename:basedir(user_data, "shikisha")) of
                Root when is_binary(Root) -> Root
            end
    end.

%% A copy of what an agent wrote, as it was read, in the flow's own
%% directory: what the gate shows and what is sent on is that copy.
-spec keep(binary(), binary(), binary()) -> ok | {error, term()}.
keep(Home, Name, Bin) ->
    file:write_file(path(Home, Name), Bin).

-spec path(binary(), binary()) -> binary().
path(Dir, Name) ->
    joined([Dir, Name]).

joined(Parts) ->
    case filename:join(Parts) of
        Path when is_binary(Path) -> Path
    end.

trimmed(Bin) ->
    case string:trim(Bin) of
        Trimmed when is_binary(Trimmed) -> Trimmed
    end.

%% A flow's file, trusting nothing: as `read/1`, from a directory reached
%% by a path with no link in it, before and after the file is read, so that
%% an agent that writes the worktree cannot send the read elsewhere.
-spec written(binary()) -> {ok, binary()} | {error, refusal()}.
written(Path) ->
    Dir = filename:dirname(Path),
    case canonical(Dir) of
        {ok, Dir} -> still(Dir, read(Path));
        _ -> {error, not_regular}
    end.

still(Dir, {ok, Bin}) ->
    case canonical(Dir) of
        {ok, Dir} -> {ok, Bin};
        _ -> {error, not_regular}
    end;
still(_Dir, Refused) ->
    Refused.

%% A file trusting nothing: a regular file, not a link, of at most
%% ?FILE_MAX bytes of UTF-8. The file is opened first and then matched with
%% what is at the path, so that one swapped for a link in between is
%% refused rather than followed.
-spec read(binary()) -> {ok, binary()} | {error, refusal()}.
read(Path) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = regular, size = Size}} when Size =< ?FILE_MAX ->
            opened(Path, file:open(Path, [read, raw, binary]));
        {ok, #file_info{type = regular}} ->
            {error, too_big};
        {ok, #file_info{}} ->
            {error, not_regular};
        {error, _} ->
            {error, missing}
    end.

opened(Path, {ok, Fd}) ->
    try
        same(file:read_file_info(Fd), file:read_link_info(Path), Fd)
    after
        file:close(Fd)
    end;
opened(_Path, {error, _}) ->
    {error, missing}.

same(
    {ok, #file_info{type = regular, inode = Inode, major_device = Device}},
    {ok, #file_info{type = regular, inode = Inode, major_device = Device}},
    Fd
) ->
    text(file:read(Fd, ?FILE_MAX + 1));
same({ok, #file_info{}}, {ok, #file_info{}}, _Fd) ->
    {error, not_regular};
same(_, _, _Fd) ->
    {error, missing}.

text(eof) ->
    {ok, <<>>};
text({ok, Bin}) when byte_size(Bin) =< ?FILE_MAX ->
    case shikisha_proto:valid(Bin) of
        true -> {ok, Bin};
        false -> {error, not_text}
    end;
text({ok, _Bin}) ->
    {error, too_big};
text({error, _}) ->
    {error, missing}.

%% One line of `events.jsonl`, with the system time in seconds.
-spec event(binary(), #{atom() => json:encode_value()}) -> ok | {error, term()}.
event(Dir, Event) ->
    Line = [json:encode(Event#{at => erlang:system_time(second)}), $\n],
    file:write_file(path(Dir, ~"events.jsonl"), Line, [append]).

-spec sha256(binary()) -> binary().
sha256(Bin) ->
    binary:encode_hex(crypto:hash(sha256, Bin), lowercase).

%% Puts `.shikisha/` in the exclude file of the git repository `Cwd` is in,
%% unless it is there. In a worktree that file is in the common git
%% directory, not in the `.git` of the working directory. No `git` is run.
-spec exclude(binary()) -> ok | none | {error, term()}.
exclude(Cwd) ->
    case common(Cwd) of
        {ok, Common} -> excluded(filename:join([Common, ~"info", ~"exclude"]));
        none -> none
    end.

excluded(File) ->
    Old =
        case small(File, ?FILE_MAX) of
            {ok, Bin} -> Bin;
            error -> <<>>
        end,
    Lines = [trimmed(Line) || Line <- binary:split(Old, ~"\n", [global])],
    case lists:member(?IGNORED, Lines) of
        true ->
            ok;
        false ->
            Sep =
                case Old of
                    <<>> -> <<>>;
                    _ -> [$\n || binary:last(Old) =/= $\n]
                end,
            maybe
                ok ?= filelib:ensure_dir(File),
                file:write_file(File, [Sep, ?IGNORED, $\n], [append])
            end
    end.

%% The common git directory of the repository `Dir` is in, found by walking
%% up to a `.git`: a directory, or a file naming the git directory of a
%% worktree, whose `commondir` names the common one.
common(Dir) ->
    Git = filename:join(Dir, ~".git"),
    case file:read_link_info(Git) of
        {ok, #file_info{type = directory}} ->
            {ok, Git};
        {ok, #file_info{type = regular}} ->
            linked(Dir, Git);
        _ ->
            case filename:dirname(Dir) of
                Dir -> none;
                Up -> common(Up)
            end
    end.

linked(Dir, Git) ->
    maybe
        {ok, <<"gitdir: ", Rest/binary>>} ?= small(Git, ?SMALL_MAX),
        GitDir = filename:absname(trimmed(Rest), Dir),
        case small(filename:join(GitDir, ~"commondir"), ?SMALL_MAX) of
            {ok, Common} -> {ok, filename:absname(trimmed(Common), GitDir)};
            error -> {ok, GitDir}
        end
    else
        _ -> none
    end.

small(Path, Max) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = regular, size = Size}} when Size =< Max ->
            case file:read_file(Path) of
                {ok, Bin} when byte_size(Bin) =< Max -> {ok, Bin};
                _ -> error
            end;
        _ ->
            error
    end.
