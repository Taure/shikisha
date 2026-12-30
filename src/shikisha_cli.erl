-module(shikisha_cli).

-export([command/2, request/1, reply/2, usage/0, patience/1]).

-type id() :: shikisha_session:id().
-type command() ::
    ls
    | {new, shikisha_fleet:opts()}
    | {show, id()}
    | {show, id(), json}
    | {send, id(), binary()}
    | {title, id(), binary()}
    | {wait, id(), pos_integer() | none}
    | {renew, id()}
    | {fresh, id()}
    | {close, id()}
    | {allow, id(), binary()}
    | {deny, id(), binary()}
    | {deny, id(), binary(), binary()}
    | {conduct, map()}
    | {flow_plan, map()}
    | {flow_build, map()}
    | {flow_task, map()}
    | flows
    | waiting
    | {waiting, count}
    | {flow_wait, shikisha_flow:id(), pos_integer() | none}
    | {flow_approve, shikisha_flow:id()}
    | {flow_approve_build, shikisha_flow:id()}
    | {flow_merge, shikisha_flow:id()}
    | {flow_hold, shikisha_flow:id()}
    | {flow_reject, shikisha_flow:id(), binary()}
    | {flow_back, shikisha_flow:id(), binary()}
    | {flow_size, shikisha_flow:id(), shikisha_config:size()}
    | {flow_show, shikisha_flow:id(), binary()}.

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
    "       shikisha new [--agent AGENT] [--mode MODE] [--model MODEL] DIR [TEXT]\n"
    "                                            open a session in DIR, TEXT its first prompt; prints its id\n"
    "       shikisha ls                          list the sessions, one per line\n"
    "       shikisha show ID                     print the permission request a session waits on\n"
    "       shikisha show ID --json              the same as one line of JSON, for a program to read\n"
    "       shikisha send ID TEXT                send a message to a session\n"
    "       shikisha title ID TEXT               rename a session\n"
    "       shikisha wait ID [SECONDS]           wait until a session waits on you; prints its state\n"
    "       shikisha renew ID                    let a session that spent its budget go on\n"
    "       shikisha fresh ID                    start a session over from a handoff it writes\n"
    "       shikisha close ID                    close a session for good, as x does in the console\n"
    "       shikisha allow ID REQUEST            allow that request, named as ls and show print it\n"
    "       shikisha deny ID REQUEST [REASON]    deny it, and tell the session why\n"
    "       shikisha conduct DIR [TEXT]           open a conductor in DIR: talk the work through, it proposes flows\n"
    "       shikisha flow plan [--author ROLE] [--reviewer ROLE] DIR TEXT\n"
    "                                            start a plan flow in DIR; prints its id\n"
    "       shikisha flow plan [--author ROLE] [--reviewer ROLE] --from ID\n"
    "                                            have session ID write a spec, then plan from it\n"
    "       shikisha flow build [--size SIZE] [--author ROLE] [--reviewer ROLE] DIR TEXT\n"
    "                                            start a build flow in a worktree beside DIR's repository\n"
    "       shikisha flow build [--size SIZE] [--author ROLE] [--reviewer ROLE] --plan ID\n"
    "                                            build the plan of an approved plan flow\n"
    "       shikisha flow task [--size SIZE] [--author ROLE] DIR TEXT\n"
    "                                            as a build, without a reviewer: the gate shows the diff\n"
    "                                            ROLE is AGENT or AGENT:MODEL, SIZE small, medium or large\n"
    "       shikisha flows                       list the flows, one per line\n"
    "       shikisha waiting [--count]           what waits on you, one per line, or how many\n"
    "       shikisha flow wait ID [SECONDS]      wait until a flow is at its gate or ended; prints its state\n"
    "       shikisha flow approve ID             approve a flow at its gate\n"
    "       shikisha flow approve ID --build     approve a plan flow and build it; prints the build's id\n"
    "       shikisha flow merge ID               squash-merge the pull request of a flow whose checks passed\n"
    "       shikisha flow hold ID                no standing order acts on the flow; it waits for you\n"
    "       shikisha flow reject ID [REASON]     end a flow at its gate\n"
    "       shikisha flow back ID TEXT           send a flow at its gate back for another round\n"
    "       shikisha flow size ID SIZE           set the size a plan flow at its gate is built at\n"
    "       shikisha flow show ID NAME           print a file the flow has read\n".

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
placed({ok, {Flow, #{cwd := Dir} = Opts}}, Here) when
    Flow =:= flow_plan; Flow =:= flow_build; Flow =:= flow_task; Flow =:= conduct
->
    case {filename:pathtype(Dir), Here} of
        {absolute, _} -> {ok, {Flow, Opts}};
        {_, none} -> usage;
        {_, _} -> {ok, {Flow, Opts#{cwd := filename:absname(Dir, Here)}}}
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
words([~"new" | Rest]) ->
    flagged(Rest, #{});
words([~"conduct", <<C, _/binary>> = Dir | Words]) when C =/= $- ->
    case spaced(Words) of
        blank -> {ok, {conduct, #{cwd => Dir}}};
        Task -> {ok, {conduct, #{cwd => Dir, task => Task}}}
    end;
words([~"flows"]) ->
    {ok, flows};
words([~"waiting"]) ->
    {ok, waiting};
words([~"waiting", ~"--count"]) ->
    {ok, {waiting, count}};
words([~"flow", ~"plan" | Rest]) ->
    planned(flow_plan, Rest, #{});
words([~"flow", ~"build" | Rest]) ->
    planned(flow_build, Rest, #{});
words([~"flow", ~"task" | Rest]) ->
    planned(flow_task, Rest, #{});
words([~"flow", Verb, Arg | Rest]) ->
    case id(Arg) of
        {ok, Id} -> flow(Verb, Id, Rest);
        error -> usage
    end;
words([Verb, Arg | Rest]) ->
    case id(Arg) of
        {ok, Id} -> verb(Verb, Id, Rest);
        error -> usage
    end;
words(_Words) ->
    usage.

%% Each flag at most once, all of them before the directory. The agent is
%% matched against the closed set here, so a name that is none is usage.
flagged([~"--mode", Mode | Rest], Opts) when Mode =/= <<>>, not is_map_key(mode, Opts) ->
    flagged(Rest, Opts#{mode => Mode});
flagged([~"--model", Model | Rest], Opts) when Model =/= <<>>, not is_map_key(model, Opts) ->
    flagged(Rest, Opts#{model => Model});
flagged([~"--agent", Name | Rest], Opts) when not is_map_key(agent, Opts) ->
    case shikisha_driver:agent(Name) of
        {ok, Agent} -> flagged(Rest, Opts#{agent => Agent});
        error -> usage
    end;
flagged(Rest, Opts) ->
    opened(Opts, Rest).

opened(_Opts, [Flag | _Rest]) when Flag =:= ~"--mode"; Flag =:= ~"--agent"; Flag =:= ~"--model" ->
    usage;
opened(_Opts, [_Dir, Flag | _Rest]) when
    Flag =:= ~"--mode"; Flag =:= ~"--agent"; Flag =:= ~"--model"
->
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
verb(~"show", Id, [~"--json"]) ->
    {ok, {show, Id, json}};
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
verb(~"close", Id, []) ->
    {ok, {close, Id}};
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

%% The roles' agents are matched against the closed set here, each flag at
%% most once and before the directory; the task is the rest. A plan flow
%% may start from a session, a build from a plan flow. A task has no
%% reviewer.
planned(Flow, [Flag, Name | Rest], Opts) when
    Flag =:= ~"--author"; Flag =:= ~"--reviewer", Flow =/= flow_task
->
    Role =
        case Flag of
            ~"--author" -> author;
            ~"--reviewer" -> reviewer
        end,
    case {is_map_key(Role, Opts), shikisha_config:role(Name)} of
        {false, {ok, #{agent := Agent, model := <<>>}}} ->
            planned(Flow, Rest, Opts#{Role => Agent});
        {false, {ok, #{}}} ->
            planned(Flow, Rest, Opts#{Role => Name});
        _ ->
            usage
    end;
planned(Flow, [~"--size", Name | Rest], Opts) when
    (Flow =:= flow_build orelse Flow =:= flow_task), not is_map_key(size, Opts)
->
    case shikisha_config:sized(Name) of
        {ok, Size} -> planned(Flow, Rest, Opts#{size => Size});
        error -> usage
    end;
planned(flow_plan, [~"--from", Session], Opts) ->
    case id(Session) of
        {ok, From} -> {ok, {flow_plan, Opts#{from => From}}};
        error -> usage
    end;
planned(flow_build, [~"--plan", Plan], Opts) ->
    case id(Plan) of
        {ok, Id} -> {ok, {flow_build, Opts#{plan => Id}}};
        error -> usage
    end;
planned(Flow, [<<C, _/binary>> = Dir | Words], Opts) when C =/= $- ->
    case spaced(Words) of
        blank -> usage;
        Task -> {ok, {Flow, Opts#{cwd => Dir, task => Task}}}
    end;
planned(_Flow, _Words, _Opts) ->
    usage.

flow(~"wait", Id, []) ->
    {ok, {flow_wait, Id, none}};
flow(~"wait", Id, [Seconds]) ->
    case byte_size(Seconds) =< ?SECONDS_DIGITS andalso id(Seconds) of
        {ok, Limit} -> {ok, {flow_wait, Id, Limit}};
        _ -> usage
    end;
flow(~"approve", Id, []) ->
    {ok, {flow_approve, Id}};
flow(~"approve", Id, [~"--build"]) ->
    {ok, {flow_approve_build, Id}};
flow(~"merge", Id, []) ->
    {ok, {flow_merge, Id}};
flow(~"hold", Id, []) ->
    {ok, {flow_hold, Id}};
flow(~"reject", Id, Words) ->
    case spaced(Words) of
        blank -> {ok, {flow_reject, Id, <<>>}};
        Text -> {ok, {flow_reject, Id, Text}}
    end;
flow(~"back", Id, Words) ->
    case spaced(Words) of
        blank -> usage;
        Text -> {ok, {flow_back, Id, Text}}
    end;
flow(~"size", Id, [Name]) ->
    case shikisha_config:sized(Name) of
        {ok, Size} -> {ok, {flow_size, Id, Size}};
        error -> usage
    end;
flow(~"show", Id, [Name]) when Name =/= <<>> ->
    {ok, {flow_show, Id, Name}};
flow(_Verb, _Id, _Words) ->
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
patience({flow_wait, _Id, none}) -> infinity;
patience({flow_wait, _Id, Seconds}) -> Seconds * 1000;
patience(_Command) -> default.

%% A command is one request from the closed set of `shikisha_conn`.
-spec request(command()) -> shikisha_conn:request().
request(ls) -> sessions;
request({new, Opts}) -> {start, Opts};
request({show, _Id}) -> sessions;
request({show, _Id, json}) -> sessions;
request({send, _Id, _Text} = Send) -> Send;
request({title, _Id, _Text} = Title) -> Title;
request({wait, Id, _Seconds}) -> {wait, Id};
request({renew, _Id} = Renew) -> Renew;
request({fresh, _Id} = Fresh) -> Fresh;
request({close, _Id} = Close) -> Close;
request({allow, _Id, _Request} = Allow) -> Allow;
request({deny, _Id, _Request} = Deny) -> Deny;
request({deny, _Id, _Request, _Text} = Deny) -> Deny;
request({conduct, Opts}) -> {flow, Opts#{kind => conduct}};
request({flow_plan, Opts}) -> {flow, Opts};
request({flow_build, Opts}) -> {flow, Opts#{kind => build}};
request({flow_task, Opts}) -> {flow, Opts#{kind => task}};
request(flows) -> flows;
request(waiting) -> status;
request({waiting, count}) -> status;
request({flow_wait, Id, _Seconds}) -> {flow_wait, Id};
request({flow_approve, Id}) -> {decide, Id, approve};
request({flow_approve_build, Id}) -> {build, Id};
request({flow_merge, Id}) -> {decide, Id, merge};
request({flow_hold, Id}) -> {decide, Id, hold};
request({flow_reject, Id, Reason}) -> {decide, Id, {reject, Reason}};
request({flow_back, Id, Text}) -> {decide, Id, {back, Text}};
request({flow_size, Id, Size}) -> {decide, Id, {size, Size}};
request({flow_show, Id, Name}) -> {flow_file, Id, Name}.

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
    pending(Id, Sessions, fun shown/3);
replied({show, Id, json}, Sessions) when is_list(Sessions) ->
    pending(Id, Sessions, fun json/3);
replied({wait, _Id, _Seconds}, {ok, State}) when is_atom(State) ->
    {ok, [atom_to_binary(State), $\n]};
replied({new, _Opts}, {ok, Id}) when is_integer(Id) ->
    {ok, [integer_to_binary(Id), $\n]};
replied({Flow, _Opts}, {ok, Id}) when
    is_integer(Id),
    (Flow =:= flow_plan orelse Flow =:= flow_build orelse Flow =:= flow_task orelse
        Flow =:= conduct)
->
    {ok, [integer_to_binary(Id), $\n]};
replied(flows, Flows) when is_list(Flows) ->
    {ok, [flowed(Info) || Info <- Flows]};
replied(waiting, #{sessions := Sessions} = Status) when is_list(Sessions) ->
    {ok, [
        [tabbed([field(Text), field(Where)]), $\n]
     || #{text := Text, where := Where} <- inbox(Status)
    ]};
replied({waiting, count}, #{sessions := Sessions} = Status) when is_list(Sessions) ->
    {ok, [integer_to_binary(length(inbox(Status))), $\n]};
replied({flow_approve_build, _Id}, {ok, Id}) when is_integer(Id) ->
    {ok, [integer_to_binary(Id), $\n]};
replied({flow_wait, _Id, _Seconds}, {ok, State}) when is_atom(State) ->
    {ok, [atom_to_binary(State), $\n]};
replied({flow_show, _Id, _Name}, {ok, Bin}) when is_binary(Bin) ->
    {ok, lines(Bin)};
replied(Command, ok) when
    is_tuple(Command),
    element(1, Command) =/= show,
    element(1, Command) =/= new,
    element(1, Command) =/= wait,
    element(1, Command) =/= flow_plan,
    element(1, Command) =/= conduct,
    element(1, Command) =/= flow_build,
    element(1, Command) =/= flow_task,
    element(1, Command) =/= flow_approve_build,
    element(1, Command) =/= flow_wait,
    element(1, Command) =/= flow_show
->
    {ok, []};
replied(_Command, {error, disconnected}) ->
    {error, ~"the daemon went away before it answered"};
replied(_Command, {error, Reason}) ->
    {error, shikisha_screen:safe(shikisha_screen:reason(Reason))}.

lines(Bin) ->
    Parts = binary:split(Bin, ~"\n", [global]),
    Lines =
        case lists:last(Parts) of
            <<>> -> lists:droplast(Parts);
            _ -> Parts
        end,
    [<<(shikisha_screen:safe(Line))/binary, $\n>> || Line <- Lines, is_binary(Line)].

%% id, state, mode, turns, cost, directory, the request it waits on, what
%% that asks, title, agent, model, the flow that owns it. Tabs between them and none inside: `safe/1` turns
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
        agent(maps:get(agent, Info, claude)),
        field(maps:get(model, Info, <<>>)),
        count(maps:get(owner, Info, none))
    ],
    [tabbed(Fields), $\n].

%% id, state, round, reason, directory, author and its session, reviewer
%% and its session, the flow's directory, its kind, the branch and the pull
%% request of a build, the turns, cost and seconds the flow has taken, then
%% its size, the models of the author and the reviewer, and the tokens it
%% has taken, what a standing order does with it, and the conductor whose
%% proposal started it.
flowed(#{id := Id, state := State, round := Round, sessions := Sessions} = Info) when
    is_integer(Id), is_atom(State), is_integer(Round), is_map(Sessions)
->
    Fields = [
        integer_to_binary(Id),
        atom_to_binary(State),
        integer_to_binary(Round),
        reason(maps:get(reason, Info, none)),
        field(maps:get(cwd, Info, <<>>)),
        role(maps:get(author, Info, none), maps:get(author, Sessions, none)),
        role(maps:get(reviewer, Info, none), maps:get(reviewer, Sessions, none)),
        field(maps:get(dir, Info, <<>>)),
        kind(maps:get(kind, Info, plan)),
        field(maps:get(branch, Info, none)),
        field(maps:get(pr, Info, none)),
        count(maps:get(turns, Info, 0)),
        money(maps:get(cost, Info, 0)),
        count(maps:get(seconds, Info, 0)),
        sized(maps:get(size, Info, none)),
        field(model(author, Info)),
        field(model(reviewer, Info)),
        count(maps:get(tokens, Info, 0)),
        order(maps:get(order, Info, none)),
        parent(maps:get(parent, Info, none))
    ],
    [tabbed(Fields), $\n].

parent(P) when is_integer(P), P > 0 -> integer_to_binary(P);
parent(_) -> ~"-".

%% What a standing order does with the flow: `-`, `held`, `by:NAME` once it
%% shipped it, `merge:NAME@UNIX` while it waits out the veto window.
order(held) ->
    ~"held";
order({by, Name}) when is_binary(Name) -> field(<<"by:", Name/binary>>);
order({merging, Name, At}) when is_binary(Name), is_integer(At) ->
    field(<<"merge:", Name/binary, "@", (integer_to_binary(At))/binary>>);
order(_) ->
    ~"-".

%% What the console's inbox would hold, from a daemon's `status`.
inbox(Status) ->
    shikisha_screen:entries(Status).

sized(Size) when Size =:= small; Size =:= medium; Size =:= large -> atom_to_binary(Size);
sized(_Size) -> ~"-".

%% The model a role of the flow runs, where it is not its agent's own.
model(Role, #{models := #{} = Models}) ->
    case maps:get(Role, Models, <<>>) of
        Model when is_binary(Model) -> Model;
        _ -> <<>>
    end;
model(_Role, _Info) ->
    <<>>.

count(Count) when is_integer(Count), Count >= 0 -> integer_to_binary(Count);
count(_Count) -> ~"-".

money(Cost) when is_number(Cost), Cost >= 0, Cost < ?COST_MAX ->
    float_to_binary(float(Cost), [{decimals, 2}]);
money(_Cost) ->
    ~"-".

kind(build) -> ~"build";
kind(task) -> ~"task";
kind(conduct) -> ~"conduct";
kind(_Kind) -> ~"plan".

reason(Reason) when is_atom(Reason) -> atom_to_binary(Reason);
reason(_Reason) -> ~"-".

role(Agent, Session) ->
    Name = agent(Agent),
    case Session of
        Id when is_integer(Id) -> <<Name/binary, ":", (integer_to_binary(Id))/binary>>;
        _ -> Name
    end.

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

pending(Id, Sessions, Print) ->
    case [Info || #{id := Other} = Info <- Sessions, Other =:= Id] of
        [#{pending := [#{id := Request, tool := Tool, input := Input} | _]}] when
            is_binary(Request), is_binary(Tool), is_map(Input)
        ->
            {ok, Print(Request, Tool, Input)};
        [#{pending := []}] ->
            {error, shikisha_screen:reason(nothing_pending)};
        [] ->
            {error, shikisha_screen:reason(not_found)}
    end.

%% The request as one line of JSON for a program. `json:encode/1` escapes the
%% control characters; every character past `~` is written as a `\u` escape
%% too, so the line is ASCII and nothing in it acts on a terminal.
json(Request, Tool, Input) ->
    Encoded = iolist_to_binary(
        json:encode(#{~"request" => Request, ~"tool" => Tool, ~"input" => Input})
    ),
    [<<<<(ascii(C))/binary>> || <<C/utf8>> <= Encoded>>, $\n].

ascii(C) when C >= 16#20, C < 16#7f ->
    <<C>>;
ascii(C) when C < 16#10000 ->
    escaped(C);
ascii(C) ->
    Low = C - 16#10000,
    <<(escaped(16#D800 bor (Low bsr 10)))/binary, (escaped(16#DC00 bor (Low band 16#3FF)))/binary>>.

escaped(C) ->
    iolist_to_binary(io_lib:format("\\u~4.16.0b", [C])).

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
