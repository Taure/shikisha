-module(shikisha_mcp_sessions).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, annotations/0, call/1]).

name() -> ~"sessions".

description() ->
    ~"Sessions, one per line. owner = flow that opened it.".

input_schema() -> #{type => object, properties => #{}}.

annotations() -> #{readOnlyHint => true}.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(_Arguments) ->
    case shikisha_mcp:run(ls) of
        {ok, Rows} ->
            {ok,
                shikisha_mcp:lines(
                    [
                        ~"id",
                        ~"state",
                        ~"mode",
                        ~"turns",
                        ~"cost",
                        ~"directory",
                        ~"request",
                        ~"asks",
                        ~"title",
                        ~"agent",
                        ~"model",
                        ~"owner"
                    ],
                    Rows
                )};
        {error, Message} ->
            {error, Message}
    end.
