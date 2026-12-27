-module(shikisha_mcp_send).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, call/1]).

name() -> ~"send".

description() ->
    ~"Send to a session you opened.".

input_schema() ->
    #{
        type => object,
        properties => #{
            session => #{type => integer},
            text => #{type => string}
        },
        required => [~"session", ~"text"]
    }.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(Arguments) ->
    maybe
        {ok, Id} ?= shikisha_mcp:session(Arguments),
        {ok, Text} ?= shikisha_mcp:text(~"text", Arguments),
        ok ?= shikisha_mcp:mine(Id),
        {ok, _} ?= shikisha_mcp:run({send, Id, Text}),
        {ok, ~"sent"}
    else
        {error, Message} -> {error, Message}
    end.
