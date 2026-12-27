-module(shikisha_mcp_close).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, annotations/0, call/1]).

name() -> ~"close".

description() ->
    ~"Close a session you opened, for good.".

input_schema() ->
    #{
        type => object,
        properties => #{session => #{type => integer}},
        required => [~"session"]
    }.

annotations() -> #{destructiveHint => true}.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(Arguments) ->
    maybe
        {ok, Id} ?= shikisha_mcp:session(Arguments),
        ok ?= shikisha_mcp:mine(Id),
        {ok, _} ?= shikisha_mcp:run({close, Id}),
        {ok, ~"closed"}
    else
        {error, Message} -> {error, Message}
    end.
