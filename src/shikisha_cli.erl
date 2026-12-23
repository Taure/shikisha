-module(shikisha_cli).

-export([command/2, request/1, reply/2, usage/0, patience/1]).

-type id() :: shikisha_session:id().
-type command() ::
    ls
    | {new, shikisha_fleet:opts()}
    | {show, id()}
    | {send, id(), binary()}
    | {title, id(), binary()}
    | {wait, id(), pos_integer() | none}
    | {renew, id()}
    | {fresh, id()}
    | {allow, id(), binary()}
    | {deny, id(), binary()}
    | {deny, id(), binary(), binary()}.

-export_type([command/0]).

-define(ID_DIGITS, 9).
-define(SECONDS_DIGITS, 6).
-define(REQUEST_BYTES, 256).
-define(COST_MAX, 1.0e9).
-define(UNKNOWN, ~"the daemon gave an answer this build does not know").

-spec usage() -> iodata().
usage() ->
    "usage: shikisha                             attach the console, starting the daemon if needed\n"
    "       shikisha daemon                      run the daemon in the foreground\n"
    "       shikisha stop                        stop the daemon, its sessions resume at the next start\n"
    "       shikisha stop --forget               close every session for good and stop the daemon\n"
    "       shikisha reload                      load a new build into the running daemon\n"
    "       shikisha new [--mode MODE] DIR [TEXT]\n"
    "                                            open a session in DIR, TEXT its first prompt; prints its id\n"
    "       shikisha ls                          list the sessions, one per line\n"
    "       shikisha show ID                     print the permission request a session waits on\n"
    "       shikisha send ID TEXT                send a message to a session\n"
    "       shikisha title ID TEXT               rename a session\n"
    "       shikisha wait ID [SECONDS]           wait until a session waits on you; prints its state\n"
    "       shikisha renew ID                    let a session that spent its budget go on\n"
    "       shikisha fresh ID                    start a session over from a handoff it writes\n"
    "       shikisha allow ID REQUEST            allow that request, named as ls and show print it\n"
    "       shikisha deny ID REQUEST [REASON]    deny it, and tell the session why\n".

%% What the words after `shikisha` ask for, a directory taken from `Here`
%% when it is not absolute. An argument that is not text is no command: the
%% runtime hands over one that is not UTF-8 as something else than a string.
-spec command(term(), binary() | none) -> {ok, command()} | usage.
command(Args, Here) when is_list(Args) ->
    Words = [Word || Arg <- Args, Word <- [text(Arg)], is_binary(Word)],
    case length(Words) =:= length(Args) of
        true -> placed(words(Words), Here);
        false -> usage
    end;
command(_Args, _Here) ->
    usage.

placed({ok, {new, #{cwd := Dir} = Opts}}, Here) ->
    case {filename:pathtype(Dir), Here} of
        {absolute, _} -> {ok, {new, Opts}};
        {_, none} -> usage;
        {_, _} -> {ok, {new, Opts#{cwd := filename:absname(Dir, Here)}}}
    end;
placed(Command, _Here) ->
    Command.

text(Arg) when is_list(Arg) ->
    try
        unicode:characters_to_binary(Arg)
    catch
        error:badarg -> error
    end;
text(_Arg) ->
    error.

words([~"ls"]) ->
    {ok, ls};
words([~"new", ~"--mode", Mode | Rest]) when Mode =/= <<>> ->
    opened(#{mode => Mode}, Rest);
words([~"new" | Rest]) ->
    opened(#{}, Rest);
words([Verb, Arg | Rest]) ->
    case id(Arg) of
        {ok, Id} -> verb(Verb, Id, Rest);
        error -> usage
    end;
words(_Words) ->
    usage.

opened(_Opts, [~"--mode" | _Rest]) ->
    usage;
opened(_Opts, [_Dir, ~"--mode" | _Rest]) ->
    usage;
opened(Opts, [Dir | Words]) when Dir =/= <<>> ->
    Given =
        case spaced(Words) of
            blank -> Opts#{cwd => Dir};
            Prompt -> Opts#{cwd => Dir, prompt => Prompt}
        end,
    {ok, {new, Given}};
opened(_Opts, _Words) ->
    usage.

%% Digits only, as `ls` prints an id: no sign and no leading zero.
id(<<First, _/binary>> = Digits) when First =/= $0, byte_size(Digits) =< ?ID_DIGITS ->
    case <<<<Digit>> || <<Digit>> <= Digits, Digit >= $0, Digit =< $9>> of
        Digits -> {ok, binary_to_integer(Digits)};
        _ -> error
    end;
id(_Other) ->
    error.

verb(~"show", Id, []) ->
    {ok, {show, Id}};
verb(~"send", Id, Words) ->
    case spaced(Words) of
        blank -> usage;
        Text -> {ok, {send, Id, Text}}
    end;
verb(~"wait", Id, []) ->
    {ok, {wait, Id, none}};
verb(~"wait", Id, [Seconds]) ->
    case byte_size(Seconds) =< ?SECONDS_DIGITS andalso id(Seconds) of
        {ok, Limit} -> {ok, {wait, Id, Limit}};
        _ -> usage
    end;
verb(~"renew", Id, []) ->
    {ok, {renew, Id}};
verb(~"fresh", Id, []) ->
    {ok, {fresh, Id}};
verb(~"title", Id, Words) ->
    case spaced(Words) of
        blank -> usage;
        Text -> {ok, {title, Id, Text}}
    end;
verb(~"allow", Id, [Request]) ->
    named(Request, {allow, Id, Request});
verb(~"deny", Id, [Request]) ->
    named(Request, {deny, Id, Request});
verb(~"deny", Id, [Request | Words]) ->
    case spaced(Words) of
        blank -> usage;
        Text -> named(Request, {deny, Id, Request, Text})
    end;
verb(_Verb, _Id, _Words) ->
    usage.

named(Request, Command) when Request =/= <<>>, byte_size(Request) =< ?REQUEST_BYTES ->
    {ok, Command};
named(_Request, _Command) ->
    usage.

-spec spaced([binary()]) -> binary() | blank.
spaced(Words) ->
    Text = joined(Words),
    case string:trim(Text) of
        <<>> -> blank;
        _ -> Text
    end.

joined([]) -> <<>>;
joined([Word]) -> Word;
joined([Word | Words]) -> <<Word/binary, " ", (joined(Words))/binary>>.

%% How long a command waits for the daemon's answer, in milliseconds: `wait`
%% as long as it was told, by default for ever, and any other `Default`.
-spec patience(command()) -> pos_integer() | infinity | default.
patience({wait, _Id, none}) -> infinity;
patience({wait, _Id, Seconds}) -> Seconds * 1000;
patience(_Command) -> default.

%% A command is one request from the closed set of `shikisha_conn`.
-spec request(command()) -> shikisha_conn:request().
request(ls) -> sessions;
request({new, Opts}) -> {start, Opts};
request({show, _Id}) -> sessions;
request({send, _Id, _Text} = Send) -> Send;
request({title, _Id, _Text} = Title) -> Title;
request({wait, Id, _Seconds}) -> {wait, Id};
request({renew, _Id} = Renew) -> Renew;
request({fresh, _Id} = Fresh) -> Fresh;
request({allow, _Id, _Request} = Allow) -> Allow;
request({deny, _Id, _Request} = Deny) -> Deny;
request({deny, _Id, _Request, _Text} = Deny) -> Deny.

%% What a command prints for the daemon's answer. Whatever a session wrote
%% goes through `shikisha_screen:safe/1` first, and an answer this build
%% cannot read is an error, never a crash.
-spec reply(command(), term()) -> {ok, iodata()} | {error, binary()}.
reply(Command, Reply) ->
    try
        replied(Command, Reply)
    catch
        error:_ -> {error, ?UNKNOWN}
    end.

replied(ls, Sessions) when is_list(Sessions) ->
    {ok, [listed(Info) || Info <- Sessions]};
replied({show, Id}, Sessions) when is_list(Sessions) ->
    case [Info || #{id := Other} = Info <- Sessions, Other =:= Id] of
        [#{pending := [#{id := Request, tool := Tool, input := Input} | _]}] when
            is_binary(Request), is_binary(Tool), is_map(Input)
        ->
            {ok, shown(Request, Tool, Input)};
        [#{pending := []}] ->
            {error, shikisha_screen:reason(nothing_pending)};
        [] ->
            {error, shikisha_screen:reason(not_found)}
    end;
replied({wait, _Id, _Seconds}, {ok, State}) when is_atom(State) ->
    {ok, [atom_to_binary(State), $\n]};
replied({new, _Opts}, {ok, Id}) when is_integer(Id) ->
    {ok, [integer_to_binary(Id), $\n]};
replied(Command, ok) when
    Command =/= ls,
    element(1, Command) =/= show,
    element(1, Command) =/= new,
    element(1, Command) =/= wait
->
    {ok, []};
replied(_Command, {error, disconnected}) ->
    {error, ~"the daemon went away before it answered"};
replied(_Command, {error, Reason}) ->
    {error, shikisha_screen:safe(shikisha_screen:reason(Reason))}.

%% id, state, mode, turns, cost, directory, the request it waits on, what
%% that asks, title, agent. Tabs between them and none inside: `safe/1` turns
%% a tab into a space.
listed(#{id := Id, state := State, turns := Turns, cost := Cost} = Info) when
    is_integer(Id), is_atom(State), is_integer(Turns), is_number(Cost), Cost >= 0, Cost < ?COST_MAX
->
    {Request, Asks} = asks(maps:get(pending, Info, [])),
    Fields = [
        integer_to_binary(Id),
        field(atom_to_binary(State)),
        field(maps:get(mode, Info, <<>>)),
        integer_to_binary(Turns),
        float_to_binary(float(Cost), [{decimals, 2}]),
        field(maps:get(cwd, Info, <<>>)),
        field(Request),
        field(Asks),
        field(maps:get(title, Info, <<>>)),
        agent(maps:get(agent, Info, claude))
    ],
    [tabbed(Fields), $\n].

%% A name that is no agent of this build is not printed.
agent(Agent) ->
    case shikisha_driver:agent(Agent) of
        {ok, Known} -> atom_to_binary(Known);
        error -> ~"-"
    end.

asks([#{id := Request, tool := Tool, summary := Summary} | _]) when
    is_binary(Request), is_binary(Tool), is_binary(Summary)
->
    {Request, <<Tool/binary, " ", Summary/binary>>};
asks([]) ->
    {<<>>, <<>>}.

%% The request in full: its id and the tool on the first line, then the input
%% as the console's request view lists it.
shown(Request, Tool, Input) ->
    Lines = [<<<<Text/binary>> || {_Style, Text} <- Line>> || Line <- shikisha_proto:full(Input)],
    [
        [field(Request), $\t, field(Tool), $\n]
        | [[shikisha_screen:safe(Line), $\n] || Line <- Lines]
    ].

field(Text) when is_binary(Text), Text =/= <<>> -> shikisha_screen:safe(Text);
field(_Other) -> ~"-".

-spec tabbed([binary()]) -> [binary() | byte()].
tabbed([Field]) -> [Field];
tabbed([Field | Fields]) -> [Field, $\t | tabbed(Fields)].
