-module(shikisha_review_gate).
-moduledoc """
The per-session reviewer write gate: pure path logic deciding whether one
classified request may touch the session's review file.

A gate names exactly one review file: the resolved worktree root, the
resolved flow directory, the exact `review-<round>.md` basename and an
optional resolved inputs directory. `derive/3` builds a gate from a cwd, a
flow directory and options, `valid/1` checks a gate's shape, and `check/3`
answers `allow` or `ask` for one request at request time.

Every decision re-resolves paths with `shikisha_sandbox:real/1` and reads link
metadata, so a gate whose paths moved goes stale and asks. The module
writes nothing and persists nothing, and it cannot prevent a same-OS-user
race between this check and a later write: it narrows what a well-behaved
reviewer may touch, not what the user it runs as could do.
""".

-export([derive/3, check/3, valid/1]).
-export_type([gate/0, classification/0]).

-type gate() :: #{
    root := binary(),
    dir := binary(),
    name := binary(),
    inputs := binary() | undefined
}.
-type classification() :: {read, binary()} | {write, binary()} | shell | network | other.

-include_lib("kernel/include/file.hrl").

%% The gate of one review round. `Cwd` and `Dir` are resolved with
%% `shikisha_sandbox:real/1`, `Dir` must lie within the root, and `Opts` names
%% the exact review file and an optional inputs directory. Any failure
%% returns no gate, tagged with the step that failed.
-spec derive(binary(), binary(), #{name := binary(), inputs => binary() | undefined}) ->
    {ok, gate()} | {error, root | dir | outside | name | inputs}.
derive(Cwd, Dir, Opts) ->
    maybe
        {ok, Root} ?= resolved(Cwd, root),
        {ok, Flow} ?= resolved(Dir, dir),
        true ?= within(Flow, Root),
        {ok, Name} ?= name_of(Opts),
        {ok, Inputs} ?= inputs_of(Opts),
        {ok, #{root => Root, dir => Flow, name => Name, inputs => Inputs}}
    else
        false -> {error, outside};
        {error, _} = Error -> Error
    end.

%% Whether `Gate` is a well-shaped gate: exactly the four keys, absolute
%% binaries, an exact review file name, optional absolute inputs and the
%% flow directory segment-aware within the root. A sibling whose name
%% merely shares a path prefix is not within.
-spec valid(term()) -> boolean().
valid(#{root := Root, dir := Dir, name := Name, inputs := Inputs} = Gate) ->
    maps:size(Gate) =:= 4 andalso
        absolute(Root) andalso
        absolute(Dir) andalso
        review_name(Name) andalso
        optional(Inputs) andalso
        within(Dir, Root);
valid(_) ->
    false.

%% Whether one classified request may proceed. `allow` only for a fresh
%% gate and a read resolving within the root or inputs, or a write landing
%% exactly on the review file. Invalid or stale gates, `shell`, `network`,
%% `other` and every ambiguity return `ask`; shell commands are never
%% inspected.
-spec check(term(), term(), binary()) -> allow | ask.
check(Gate, Classification, Cwd) ->
    case fresh(Gate) of
        true -> decide(Gate, Classification, Cwd);
        false -> ask
    end.

%% A gate is fresh when it is valid and each stored path still resolves to
%% the very path it holds.
-spec fresh(term()) -> boolean().
fresh(Gate) ->
    valid(Gate) andalso still(Gate).

-spec still(term()) -> boolean().
still(#{root := Root, dir := Dir, inputs := Inputs}) ->
    same(Root) andalso same(Dir) andalso (Inputs =:= undefined orelse same(Inputs));
still(_) ->
    false.

%% Whether `Path` still resolves to itself.
-spec same(term()) -> boolean().
same(Path) ->
    resolve(Path) =:= {ok, Path}.

-spec decide(term(), term(), term()) -> allow | ask.
decide(#{dir := Dir, name := Name}, {write, Path}, Cwd) ->
    write(Dir, Name, Path, Cwd);
decide(#{root := Root, inputs := Inputs}, {read, Path}, Cwd) ->
    read(Root, Inputs, Path, Cwd);
decide(_, _, _) ->
    ask.

%% Whether a write of `Path` against `Cwd` lands exactly on the review
%% file: the candidate is inspected as it stands, its parent resolved and
%% required to equal the gate's directory, its basename to equal the
%% gate's name.
-spec write(term(), term(), term(), term()) -> allow | ask.
write(Dir, Name, Path, Cwd) ->
    maybe
        {ok, Candidate} ?= candidate(Path, Cwd),
        {ok, Parts} ?= segments(Candidate),
        true ?= writable(Candidate),
        {ok, Parent} ?= parent(Parts, Name),
        {ok, Resolved} ?= resolve(Parent),
        true ?= (Resolved =:= Dir),
        allow
    else
        _ -> ask
    end.

%% Whether a read of `Path` against `Cwd` resolves within the root or the
%% optional inputs directory.
-spec read(term(), term(), term(), term()) -> allow | ask.
read(Root, Inputs, Path, Cwd) ->
    maybe
        {ok, Candidate} ?= candidate(Path, Cwd),
        {ok, _} ?= segments(Candidate),
        {ok, Resolved} ?= resolve(Candidate),
        true ?= (within(Resolved, Root) orelse within_inputs(Resolved, Inputs)),
        allow
    else
        _ -> ask
    end.

%% Whether `Path` is within the optional inputs directory.
-spec within_inputs(binary(), term()) -> boolean().
within_inputs(_Path, undefined) ->
    false;
within_inputs(Path, Inputs) ->
    within(Path, Inputs).

%% The candidate made absolute: an absolute path as it stands, a relative
%% one joined onto `Cwd` without normalising, so `.` and `..` segments
%% stay visible to `segments/1`. Empty and non-binary paths, and a
%% non-absolute `Cwd`, are errors.
-spec candidate(term(), term()) -> {ok, binary()} | error.
candidate(<<$/, _/binary>> = Path, _Cwd) ->
    {ok, Path};
candidate(Path, <<$/, _/binary>> = Cwd) when is_binary(Path), byte_size(Path) > 0 ->
    {ok, iolist_to_binary([Cwd, ~"/", Path])};
candidate(_, _) ->
    error.

%% The segments of an absolute candidate, or `error` when any segment is
%% `.` or `..`: those are refused before any resolution.
-spec segments(term()) -> {ok, [binary()]} | error.
segments(<<$/, Rest/binary>>) ->
    Parts = binary:split(Rest, ~"/", [global]),
    case lists:member(~".", Parts) orelse lists:member(~"..", Parts) of
        true -> error;
        false -> {ok, Parts}
    end;
segments(_) ->
    error.

%% Whether the candidate may be written as it stands: a regular file or
%% nothing there yet. Any other existing entry, and any other error,
%% refuses. The final component is not followed, so a link planted at the
%% review path itself refuses.
-spec writable(binary()) -> boolean().
writable(Candidate) ->
    case file:read_link_info(Candidate) of
        {ok, #file_info{type = regular}} -> true;
        {ok, #file_info{}} -> false;
        {error, enoent} -> true;
        {error, _} -> false
    end.

%% The parent directory of a candidate whose last segment is exactly
%% `Name`, or `error` when the last segment is anything else.
-spec parent([binary()], term()) -> {ok, binary()} | error.
parent([], _) ->
    error;
parent([Last], Name) ->
    case Last =:= Name of
        true -> {ok, ~"/"};
        false -> error
    end;
parent([Part | Rest], Name) ->
    case parent(Rest, Name) of
        {ok, ~"/"} ->
            {ok, <<$/, Part/binary>>};
        {ok, Parent} ->
            {ok, <<$/, Part/binary, Parent/binary>>};
        error ->
            error
    end.

%% Whether `Path` is `Dir` itself or below it, segment by segment. The
%% root directory contains every absolute path.
-spec within(term(), term()) -> boolean().
within(Path, Dir) when is_binary(Path), is_binary(Dir) ->
    absolute(Path) andalso (Dir =:= ~"/" orelse Path =:= Dir orelse below(Path, Dir));
within(_, _) ->
    false.

%% Whether `Path` starts with `Dir` followed by a slash.
-spec below(binary(), binary()) -> boolean().
below(Path, Dir) ->
    case binary:match(Path, iolist_to_binary([Dir, ~"/"])) of
        {0, _} -> true;
        _ -> false
    end.

%% The resolved path of an absolute binary: every link followed, `.` and
%% `..` removed, or `error` when any part is missing.
-spec resolve(term()) -> {ok, binary()} | error.
resolve(<<$/, _/binary>> = Path) ->
    case shikisha_sandbox:real(binary_to_list(Path)) of
        {ok, Real} -> {ok, list_to_binary(Real)};
        error -> error
    end;
resolve(_) ->
    error.

%% The resolved path of `Path`, tagged with `Tag` when it fails.
-spec resolved(term(), root | dir | inputs) -> {ok, binary()} | {error, root | dir | inputs}.
resolved(Path, Tag) ->
    case resolve(Path) of
        {ok, Bin} -> {ok, Bin};
        error -> {error, Tag}
    end.

%% The review file name of `Opts`, or an error when it is missing or not
%% exactly `review-<round>.md`.
-spec name_of(term()) -> {ok, binary()} | {error, name}.
name_of(#{name := Name}) when is_binary(Name) ->
    case review_name(Name) of
        true -> {ok, Name};
        false -> {error, name}
    end;
name_of(_) ->
    {error, name}.

%% The optional inputs directory of `Opts`, resolved, or an error.
-spec inputs_of(term()) -> {ok, binary() | undefined} | {error, inputs}.
inputs_of(Opts) when is_map(Opts) ->
    case maps:get(inputs, Opts, undefined) of
        undefined ->
            {ok, undefined};
        Path ->
            case resolve(Path) of
                {ok, Bin} -> {ok, Bin};
                error -> {error, inputs}
            end
    end;
inputs_of(_) ->
    {error, inputs}.

%% Whether `Name` is exactly `review-<round>.md` with one to six digits.
-spec review_name(term()) -> boolean().
review_name(Name) when is_binary(Name) ->
    re:run(Name, "^review-[0-9]{1,6}\\.md$", [{capture, none}]) =:= match;
review_name(_) ->
    false.

%% Whether `Path` is an absolute binary.
-spec absolute(term()) -> boolean().
absolute(<<$/, _/binary>>) ->
    true;
absolute(_) ->
    false.

%% Whether an optional path is absent or an absolute binary.
-spec optional(term()) -> boolean().
optional(undefined) ->
    true;
optional(Path) ->
    absolute(Path).
