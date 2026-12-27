-module(shikisha_mcp_remember).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, call/1]).

name() -> ~"remember".

description() -> ~"Keep a note for later conductors: one line, at most 300 bytes.".

input_schema() ->
    #{type => object, properties => #{note => #{type => string}}, required => [~"note"]}.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(Arguments) ->
    maybe
        {ok, Note} ?= shikisha_mcp:text(~"note", Arguments),
        case shikisha_mcp:ask({remember, Note}) of
            ok -> {ok, ~"kept"};
            {error, Reason} -> {error, shikisha_screen:safe(shikisha_screen:reason(Reason))};
            _ -> {error, ~"the daemon gave an answer this build does not know"}
        end
    else
        {error, Message} -> {error, Message}
    end.
