-module(shikisha_mcp_notes).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, annotations/0, call/1]).

name() -> ~"notes".

description() -> ~"The notes conductors kept, numbered.".

input_schema() -> #{type => object, properties => #{}}.

annotations() -> #{readOnlyHint => true}.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(_Arguments) ->
    case shikisha_mcp:ask(notes) of
        [] ->
            {ok, ~"no notes"};
        Notes when is_list(Notes) ->
            {ok, iolist_to_binary(numbered(1, [Note || Note <- Notes, is_binary(Note)]))};
        {error, Reason} ->
            {error, shikisha_screen:safe(shikisha_screen:reason(Reason))};
        _ ->
            {error, ~"the daemon gave an answer this build does not know"}
    end.

-spec numbered(pos_integer(), [binary()]) -> [iodata()].
numbered(_N, []) ->
    [];
numbered(N, [Note | Notes]) ->
    [[integer_to_binary(N), ~". ", shikisha_screen:safe(Note), $\n] | numbered(N + 1, Notes)].
