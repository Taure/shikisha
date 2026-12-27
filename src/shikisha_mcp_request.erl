-module(shikisha_mcp_request).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, annotations/0, call/1]).

name() -> ~"request".

description() ->
    ~"The permission request a session waits on. Only the operator answers it.".

input_schema() ->
    #{
        type => object,
        properties => #{session => #{type => integer}},
        required => [~"session"]
    }.

annotations() -> #{readOnlyHint => true}.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(Arguments) ->
    maybe
        {ok, Id} ?= shikisha_mcp:session(Arguments),
        shikisha_mcp:run({show, Id})
    else
        {error, Message} -> {error, Message}
    end.
