-module(shikisha_mcp_flows).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, annotations/0, call/1]).

name() -> ~"flows".

description() ->
    ~"Flows, one per line. A flow at gate waits on the operator.".

input_schema() -> #{type => object, properties => #{}}.

annotations() -> #{readOnlyHint => true}.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(_Arguments) ->
    case shikisha_mcp:run(flows) of
        {ok, Rows} ->
            {ok,
                shikisha_mcp:lines(
                    [
                        ~"id",
                        ~"state",
                        ~"round",
                        ~"reason",
                        ~"directory",
                        ~"author",
                        ~"reviewer",
                        ~"files",
                        ~"kind",
                        ~"branch",
                        ~"pr",
                        ~"turns",
                        ~"cost",
                        ~"seconds",
                        ~"size",
                        ~"author model",
                        ~"reviewer model",
                        ~"tokens"
                    ],
                    Rows
                )};
        {error, Message} ->
            {error, Message}
    end.
