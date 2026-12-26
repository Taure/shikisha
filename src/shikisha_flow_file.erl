-module(shikisha_flow_file).

-include_lib("kernel/include/file.hrl").

-export([dir/2, path/2, read/1, event/2, sha256/1, exclude/1]).

-define(FILE_MAX, 1048576).
-define(SMALL_MAX, 4096).
-define(IGNORED, ~".shikisha/").

-type refusal() :: missing | not_regular | too_big | not_text.

-export_type([refusal/0]).

%% A new directory for flow `Id` under `.shikisha/flows` of `Cwd`, named by
%% the time as well, so that a flow of a later daemon with the same id gets
%% a directory of its own.
-spec dir(binary(), pos_integer()) -> {ok, binary()} | {error, term()}.
dir(Cwd, Id) ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:universal_time(),
    Name = iolist_to_binary(
        io_lib:format("~4..0B~2..0B~2..0B-~2..0B~2..0B~2..0B-~B", [Y, Mo, D, H, Mi, S, Id])
    ),
    Dir = joined([Cwd, ~".shikisha", ~"flows", Name]),
    case filelib:ensure_path(Dir) of
        ok -> {ok, Dir};
        {error, Reason} -> {error, Reason}
    end.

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

%% What an agent wrote, trusting nothing: a regular file, not a link, of at
%% most ?FILE_MAX bytes of UTF-8.
-spec read(binary()) -> {ok, binary()} | {error, refusal()}.
read(Path) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = regular, size = Size}} when Size =< ?FILE_MAX ->
            text(file:read_file(Path));
        {ok, #file_info{type = regular}} ->
            {error, too_big};
        {ok, #file_info{}} ->
            {error, not_regular};
        {error, _} ->
            {error, missing}
    end.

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
