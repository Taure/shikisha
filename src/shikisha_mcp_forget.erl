-module(shikisha_mcp_forget).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, call/1]).

name() -> ~"forget".

description() -> ~"Drop a note by its number in notes.".

input_schema() ->
    #{type => object, properties => #{number => #{type => integer}}, required => [~"number"]}.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(#{~"number" := N}) when is_integer(N), N > 0 ->
    case shikisha_mcp:ask({forget, N}) of
        ok -> {ok, ~"forgotten"};
        {error, Reason} -> {error, shikisha_screen:safe(shikisha_screen:reason(Reason))};
        _ -> {error, ~"the daemon gave an answer this build does not know"}
    end;
call(_Arguments) ->
    {error, ~"number must be a note's number"}.
