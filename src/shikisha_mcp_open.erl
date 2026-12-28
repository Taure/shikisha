-module(shikisha_mcp_open).
-behaviour(madoguchi_tool).

-export([name/0, description/0, input_schema/0, call/1]).

name() -> ~"open".

description() ->
    ~"Open a session under your directory for work too small for a flow. Its permission requests go to the operator.".

input_schema() ->
    #{
        type => object,
        properties => #{
            directory => #{type => string, description => ~"relative to yours"},
            prompt => #{type => string},
            agent => #{type => string, description => ~"claude (default), opencode, vibe or pi"},
            model => #{type => string},
            title => #{type => string}
        },
        required => [~"directory", ~"prompt"]
    }.

-spec call(map()) -> {ok, binary()} | {error, binary()}.
call(Arguments) ->
    maybe
        {ok, Dir} ?= shikisha_mcp:text(~"directory", Arguments),
        {ok, Prompt} ?= shikisha_mcp:text(~"prompt", Arguments),
        {ok, Cwd} ?= shikisha_mcp:place(Dir),
        Opts = maps:merge(
            #{cwd => Cwd, prompt => Prompt, owner => shikisha_mcp:flow()},
            maps:with([agent, model], given(Arguments))
        ),
        {ok, Shown} ?= shikisha_mcp:run({new, Opts}),
        {Id, <<>>} = string:to_integer(string:trim(Shown)),
        titled(Id, maps:get(~"title", Arguments, none))
    else
        {error, Message} -> {error, Message}
    end.

given(Arguments) ->
    #{
        Key => Value
     || {Key, Name} <- [{agent, ~"agent"}, {model, ~"model"}],
        Value <- [maps:get(Name, Arguments, none)],
        is_binary(Value),
        Value =/= <<>>
    }.

titled(Id, Title) when is_integer(Id) ->
    Opened = <<"opened session ", (integer_to_binary(Id))/binary>>,
    case is_binary(Title) andalso Title =/= <<>> of
        true ->
            case shikisha_mcp:run({title, Id, Title}) of
                {ok, _} -> {ok, Opened};
                {error, Message} -> {ok, <<Opened/binary, "; not titled: ", Message/binary>>}
            end;
        false ->
            {ok, Opened}
    end.
