-module(shikisha_mcp_file).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, annotations/0, call/1]).

name() -> ~"flow_file".

description() ->
    ~"A file of a flow: plan.md, review-N.md, diff-N.md, pr.md, ...".

input_schema() ->
    #{
        type => object,
        properties => #{
            flow => #{type => integer},
            name => #{type => string}
        },
        required => [~"flow", ~"name"]
    }.

annotations() -> #{readOnlyHint => true}.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(#{~"flow" := Flow} = Arguments) when is_integer(Flow), Flow > 0 ->
    maybe
        {ok, Name} ?= shikisha_mcp:text(~"name", Arguments),
        case shikisha_mcp:ask({flow_file, Flow, Name}) of
            {ok, Text} when is_binary(Text) -> {ok, Text};
            {error, Reason} -> {error, shikisha_screen:safe(shikisha_screen:reason(Reason))};
            _ -> {error, ~"the daemon gave an answer this build does not know"}
        end
    end;
call(_Arguments) ->
    {error, ~"flow must be a flow id"}.
