-module(shikisha_mcp_title).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, call/1]).

name() -> ~"title".

description() ->
    ~"Rename a session you opened.".

input_schema() ->
    #{
        type => object,
        properties => #{
            session => #{type => integer},
            title => #{type => string}
        },
        required => [~"session", ~"title"]
    }.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(Arguments) ->
    maybe
        {ok, Id} ?= shikisha_mcp:session(Arguments),
        {ok, Title} ?= shikisha_mcp:text(~"title", Arguments),
        ok ?= shikisha_mcp:mine(Id),
        {ok, _} ?= shikisha_mcp:run({title, Id, Title}),
        {ok, ~"titled"}
    else
        {error, Message} -> {error, Message}
    end.
