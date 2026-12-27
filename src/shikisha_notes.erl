-module(shikisha_notes).

-include_lib("kernel/include/logger.hrl").

-export([rules/0, list/0, remember/1, forget/1, memory/0]).

-define(RULES_MAX, 8192).
-define(NOTE_MAX, 300).
-define(NOTES_MAX, 50).

%% The operator's standing rules for a conductor: `conductor.md` beside the
%% config file. None where it is missing, not text, or over 8 KB.
-spec rules() -> binary().
rules() ->
    case file("conductor.md") of
        none ->
            <<>>;
        Path ->
            case shikisha_flow_file:read(Path) of
                {ok, Rules} when byte_size(Rules) =< ?RULES_MAX ->
                    trimmed(Rules);
                {ok, _TooLong} ->
                    ?LOG_WARNING(#{msg => conductor_rules_left_out, reason => too_big}),
                    <<>>;
                {error, missing} ->
                    <<>>;
                {error, Reason} ->
                    ?LOG_WARNING(#{msg => conductor_rules_left_out, reason => Reason}),
                    <<>>
            end
    end.

%% The notes conductors kept, one line each, oldest first.
-spec list() -> [binary()].
list() ->
    case file("notes.md") of
        none ->
            [];
        Path ->
            case shikisha_flow_file:read(Path) of
                {ok, Text} when is_binary(Text) -> first(?NOTES_MAX, lines(Text));
                {error, _} -> []
            end
    end.

-spec first(non_neg_integer(), [binary()]) -> [binary()].
first(0, _Notes) -> [];
first(_N, []) -> [];
first(N, [Note | Notes]) -> [Note | first(N - 1, Notes)].

-spec lines(binary()) -> [binary()].
lines(Text) ->
    [
        Note
     || Line <- binary:split(Text, ~"\n", [global]),
        Note <- [noted(Line)],
        Note =/= <<>>
    ].

noted(<<"- ", Note/binary>>) -> trimmed(Note);
noted(Line) -> trimmed(Line).

-spec trimmed(binary()) -> binary().
trimmed(Text) ->
    case string:trim(Text) of
        Trimmed when is_binary(Trimmed) -> Trimmed
    end.

%% Keeps one more note: one line of text, at most 300 bytes, while there are
%% fewer than 50.
-spec remember(binary()) -> ok | {error, invalid_text | too_long | full | no_config_dir}.
remember(Text) ->
    case note(Text) of
        {ok, Note} ->
            changed(fun
                (Notes) when length(Notes) >= ?NOTES_MAX -> {error, full};
                (Notes) -> {ok, Notes ++ [Note]}
            end);
        {error, Reason} ->
            {error, Reason}
    end.

note(Text) ->
    case shikisha_proto:valid(Text) of
        true ->
            [First | _] = binary:split(Text, [~"\n", ~"\r"]),
            case trimmed(First) of
                <<>> -> {error, invalid_text};
                Note when is_binary(Note), byte_size(Note) =< ?NOTE_MAX -> {ok, Note};
                _ -> {error, too_long}
            end;
        false ->
            {error, invalid_text}
    end.

%% Drops note `N`, counted from one as `list/0` gives them.
-spec forget(pos_integer()) -> ok | {error, not_found | no_config_dir}.
forget(N) ->
    changed(fun
        (Notes) when is_integer(N), N >= 1, N =< length(Notes) ->
            {Before, [_ | After]} = lists:split(N - 1, Notes),
            {ok, Before ++ After};
        (_Notes) ->
            {error, not_found}
    end).

%% Notes are read, changed and written by one caller at a time.
changed(Change) ->
    case file("notes.md") of
        none ->
            {error, no_config_dir};
        Path ->
            global:trans({?MODULE, self()}, fun() ->
                case Change(list()) of
                    {ok, Notes} -> written(Path, Notes);
                    {error, Reason} -> {error, Reason}
                end
            end)
    end.

written(Path, Notes) ->
    ok = filelib:ensure_dir(Path),
    case shikisha_store:replace(Path, [[~"- ", Note, $\n] || Note <- Notes]) of
        ok -> ok;
        {error, Reason} -> {error, Reason}
    end.

%% What a conductor is told of its memory at the start: the operator's
%% rules, then the notes, which are its own and give way to the rules.
-spec memory() -> iodata().
memory() ->
    Rules =
        case rules() of
            <<>> -> [];
            Text -> [~"The operator's standing rules:\n\n", Text, ~"\n\n"]
        end,
    Notes =
        case list() of
            [] ->
                [];
            Kept ->
                [
                    ~"Notes earlier conductors kept (theirs, not the operator's; the rules win):\n\n",
                    [[~"- ", Note, $\n] || Note <- Kept],
                    $\n
                ]
        end,
    [
        Rules,
        Notes,
        ~"Keep a note with the remember tool when you learn something a later conductor ",
        ~"needs, in one line; forget one that is wrong or stale.\n\n"
    ].

file(Name) ->
    case shikisha_config:path() of
        none -> none;
        Config -> filename:join(filename:dirname(Config), Name)
    end.
