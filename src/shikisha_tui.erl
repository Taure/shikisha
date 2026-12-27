-module(shikisha_tui).
-behaviour(gen_server).

-export([run/1, read/3, fired/2, held/1, dropped/1, title/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(ENTER, ~"\e[?1049h\e[?25l\e[?7l\e[?2004h\e[2J").
-define(LEAVE, ~"\e[?2026l\e[?2004l\e[?7h\e[?25h\e[?1049l").
%% Out of the alternate screen with wrapping and the cursor on, so that what
%% is written goes to the terminal's own scrollback.
-define(OUT, ~"\e[?7h\e[?25h\e[?1049l\r\n").
-define(BELL, ~"\a").
%% The window title is pushed when the console starts and popped when it
%% ends, so that the terminal gets back the one it had.
-define(TITLE_PUSH, ~"\e[22;0t").
-define(TITLE_POP, ~"\e[23;0t").
%% A terminal that knows synchronized output shows a frame whole or not at all.
-define(FRAME_START, ~"\e[?2026h").
-define(FRAME_END, ~"\e[?2026l").
-define(PASTE_MAX, (1 bsl 20)).
-define(SKIP_GAP_MS, 2000).
%% How long an Esc at the end of a read waits for the rest of a sequence.
-define(ESC_MS, 50).

%% `{esc, Pressed, Part, Keys}`: an Esc acted at `Pressed`, and `Part` came
%% after it, which may still be the start of a paste. `Keys` says whether
%% `Part` are keys if it is not.
-type unread() ::
    binary() | {skip, binary(), integer()} | {esc, integer(), binary(), boolean()}.
-define(SETTLE_MS, 40).
%% What may follow an Esc on the way to the start of a paste.
-define(STARTING(Part),
    (Part =:= ~"[" orelse Part =:= ~"[2" orelse Part =:= ~"[20" orelse Part =:= ~"[200")
).
-define(TICK_MS, 1000).
-define(SPIN_MS, 100).

-spec run(pid()) -> ok.
run(Client) ->
    ok = shell:start_interactive({noshell, raw}),
    ok = io:setopts([binary, {encoding, unicode}]),
    ok = io:put_chars([?TITLE_PUSH, ?ENTER]),
    {ok, Pid} = gen_server:start(?MODULE, Client, []),
    Ref = monitor(process, Pid),
    receive
        {'DOWN', Ref, process, Pid, _Reason} -> ok
    end,
    io:put_chars([?LEAVE, ?TITLE_POP]).

init(Client) ->
    _ = shikisha_client:watch(Client),
    _ = monitor(process, Client),
    Tui = self(),
    _ = proc_lib:spawn_link(fun() -> read(Tui) end),
    _ = erlang:send_after(?TICK_MS, self(), tick),
    {ok, Here} = file:get_cwd(),
    Ui = shikisha_screen:new(utf8(Here), utf8(os:getenv("HOME", Here))),
    Rung = Ui#{bell := os:getenv("SHIKISHA_BELL", "on") =/= "off"},
    State = #{
        ui => Rung,
        due => false,
        client => Client,
        unread => <<>>,
        held => none,
        seen => none,
        flows => [],
        title => none,
        file => none,
        kept => none,
        spin => false
    },
    {ok, render(State)}.

handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast(_Request, State) ->
    {noreply, State}.

%% A console that ends while the log is out goes back to its own screen
%% first, so that leaving it shows the shell where it was.
terminate(_Reason, #{ui := #{mode := transcript}}) ->
    io:put_chars(?ENTER);
terminate(_Reason, _State) ->
    ok.

handle_info({input, eof}, State) ->
    {stop, normal, State};
handle_info({'DOWN', _Ref, process, Client, _Reason}, #{client := Client} = State) ->
    {stop, normal, State};
handle_info({input, Typed, At}, #{unread := Unread} = State) ->
    {Keys, Rest} = read(Unread, Typed, At),
    typed(Keys, held(State#{unread := Rest}));
%% An Esc that nothing followed is the key, and what came after it and
%% started no paste are keys too.
handle_info({held, Ref}, #{held := Ref, unread := Unread} = State) ->
    {Keys, Rest} = fired(Unread, erlang:monotonic_time(millisecond)),
    typed(Keys, held(State#{unread := Rest, held := none}));
handle_info({shikisha, _Id, _Event}, #{due := false} = State) ->
    _ = erlang:send_after(?SETTLE_MS, self(), render),
    {noreply, State#{due := true}};
handle_info(render, State) ->
    {noreply, render(State#{due := false})};
handle_info(spin, State) ->
    {noreply, render(State#{spin := false})};
handle_info(tick, State) ->
    _ = erlang:send_after(?TICK_MS, self(), tick),
    {noreply, render(State)};
handle_info(_Info, State) ->
    {noreply, State}.

utf8(Chars) ->
    case unicode:characters_to_binary(Chars) of
        Utf8 when is_binary(Utf8) -> Utf8;
        _ -> ~"/"
    end.

read(Tui) ->
    case io:get_chars(~"", 1024) of
        Typed when is_binary(Typed); is_list(Typed) ->
            Tui ! {input, unicode:characters_to_binary(Typed), erlang:monotonic_time(millisecond)},
            read(Tui);
        _ ->
            Tui ! {input, eof}
    end.

%% The read that brings the console back from the scrollback is that key and
%% nothing else, and what was typed before the frame was seen again answers
%% nothing.
typed(_Keys, #{ui := #{mode := transcript} = Ui} = State) ->
    Back = shown(Ui, State#{ui := Ui#{mode := normal}}),
    {noreply, drained(render(Back))};
typed(Keys, #{ui := Ui, client := Client} = State) ->
    case press(Keys, Ui, Client) of
        quit -> {stop, normal, State};
        Next -> {noreply, render(shown(Ui, State#{ui := Next}))}
    end.

drained(#{unread := Unread} = State) ->
    receive
        {input, eof} = Eof ->
            self() ! Eof,
            State;
        {input, Typed, At} ->
            {_Dropped, Rest} = read(Unread, Typed, At),
            drained(State#{unread := Rest})
    after wait(Unread) -> State#{unread := dropped(Unread), held := none}
    end.

%% An Esc that ends what was drained waits for what it may start. If
%% nothing follows it is dropped with the rest, but what comes after it is
%% still read as a paste if it starts one.
wait(~"\e") -> ?ESC_MS;
wait(_Unread) -> 0.

-spec dropped(unread()) -> unread().
dropped(~"\e") -> {esc, erlang:monotonic_time(millisecond), <<>>, true};
dropped({esc, Pressed, <<_, _/binary>> = Part, _Keys}) -> {esc, Pressed, Part, false};
dropped(Unread) -> Unread.

%% An Esc left at the end of a read waits a moment for the rest of what it
%% may start, such as a paste, and so does the start of a paste cut off by
%% the end of a read. What came after an Esc that acted waits for the rest
%% of the gap, and so does a paste whose end has not come.
-spec held(#{unread := unread(), held := reference() | none, atom() => term()}) ->
    #{unread := unread(), held := reference() | none, atom() => term()}.
held(#{unread := ~"\e"} = State) ->
    timer(?ESC_MS, State);
held(#{unread := <<"\e", Part/binary>>} = State) when ?STARTING(Part) ->
    timer(?ESC_MS, State);
held(#{unread := <<"\e[200~", _/binary>>} = State) ->
    timer(?SKIP_GAP_MS, State);
held(#{unread := {esc, _Pressed, <<_, _/binary>>, true}} = State) ->
    timer(?SKIP_GAP_MS, State);
held(State) ->
    State#{held := none}.

timer(Ms, State) ->
    Ref = make_ref(),
    _ = erlang:send_after(Ms, self(), {held, Ref}),
    State#{held := Ref}.

%% What a wait that ran out leaves: the Esc as a key, and what came after
%% one that acted as its keys, or nothing if they were dropped.
-spec fired(unread(), integer()) -> {[shikisha_screen:key()], unread()}.
fired(~"\e", Now) ->
    {[esc], {esc, Now, <<>>, true}};
%% A paste start that stopped short is an Esc and what came after it, as
%% after Alt+[, and the rest of the paste start is still a paste in the gap.
fired(<<"\e", Part/binary>>, Now) when ?STARTING(Part) ->
    {[esc], {esc, Now, binary:copy(Part), true}};
%% A paste whose end did not come is dropped, and what still comes of it is
%% skipped up to its end or the next gap, never read as keys.
fired(<<"\e[200~", _/binary>> = Unread, Now) ->
    {[], {skip, ending(Unread), Now}};
fired({esc, _Pressed, Part, true}, _Now) ->
    {Keys, _Rest} = shikisha_screen:keys(Part),
    {Keys, <<>>};
fired({esc, _Pressed, _Part, false}, _Now) ->
    {[], <<>>};
fired(Unread, _Now) ->
    {[], Unread}.

%% The keys of what was typed, and what is left of it for the next read. A
%% paste longer than ?PASTE_MAX is dropped, and what comes after is skipped
%% up to its end, never taken for keys. A skip that hears nothing for
%% ?SKIP_GAP_MS ends, so that a paste that never ends cannot keep the
%% console deaf. `Now` is when the reader had the bytes, not when they are
%% handled. An Esc that ends what was read is left for the next read.
%% Where the rest of a paste start came too late for it, the Esc has been
%% pressed, but what comes is still read as a paste: nobody types `[200~`.
-spec read(unread(), binary(), integer()) -> {[shikisha_screen:key()], unread()}.
read({esc, Pressed, Part, Keys}, Typed, Now) ->
    Bytes = <<Part/binary, Typed/binary>>,
    %% What waits under a timer of its own is judged by that timer.
    Gap = Now - Pressed =< ?SKIP_GAP_MS orelse (Keys andalso Part =/= <<>>),
    case Bytes of
        <<"[200~", _/binary>> when Gap ->
            read(~"\e", Bytes, Now);
        _ when Gap, byte_size(Bytes) > 0, byte_size(Bytes) < 5 ->
            case binary:longest_common_prefix([Bytes, ~"[200~"]) =:= byte_size(Bytes) of
                true -> {[], {esc, Pressed, Bytes, Keys}};
                false when Keys -> read(<<>>, Bytes, Now);
                false -> read(<<>>, Typed, Now)
            end;
        _ when Keys ->
            read(<<>>, Bytes, Now);
        _ ->
            read(<<>>, Typed, Now)
    end;
read({skip, _Tail, Since}, Typed, Now) when Now - Since > ?SKIP_GAP_MS ->
    read(<<>>, Typed, Now);
read({skip, Tail, _Since}, Typed, Now) ->
    Bytes = <<Tail/binary, Typed/binary>>,
    case binary:split(Bytes, ~"\e[201~") of
        [_Pasted, After] -> read(<<>>, After, Now);
        [_] -> {[], {skip, ending(Bytes), Now}}
    end;
read(Unread, Typed, Now) ->
    Bytes = <<Unread/binary, Typed/binary>>,
    case shikisha_screen:keys(Bytes) of
        {Keys, Rest} when byte_size(Rest) > ?PASTE_MAX ->
            {Keys, {skip, ending(Rest), Now}};
        {_Keys, <<>>} = Read when
            byte_size(Bytes) > 0, binary_part(Bytes, byte_size(Bytes), -1) =:= ~"\e"
        ->
            before_esc(Bytes, Read);
        Read ->
            Read
    end.

before_esc(Bytes, Read) ->
    case shikisha_screen:keys(binary_part(Bytes, 0, byte_size(Bytes) - 1)) of
        {Keys, <<>>} -> {Keys, ~"\e"};
        _ -> Read
    end.

%% The bytes at the end that could start the end of a paste.
ending(Bytes) ->
    binary:copy(binary:part(Bytes, byte_size(Bytes), -min(5, byte_size(Bytes)))).

press([Key | Keys], Ui, Client) ->
    #{sessions := Sessions} = status(Client),
    {Next, Actions} = shikisha_screen:key(Key, Ui, Sessions),
    case act(Actions, Next, Client) of
        quit -> quit;
        Acted -> press(Keys, Acted, Client)
    end;
press([], Ui, _Client) ->
    Ui.

act([quit | _], _Ui, _Client) ->
    quit;
act([{decide, Id, Decision} = Action | Actions], Ui, Client) ->
    Note =
        case shikisha_client:call(Client, Action) of
            ok -> decided(Id, Decision);
            {error, Reason} -> shikisha_screen:reason(Reason);
            _ -> shikisha_screen:reason(unknown)
        end,
    act(Actions, Ui#{note := Note}, Client);
act([{build, Plan} = Action | Actions], Ui, Client) ->
    Note =
        case shikisha_client:call(Client, Action) of
            {ok, Id} when is_integer(Id) ->
                iolist_to_binary([
                    ~"flow ",
                    integer_to_binary(Plan),
                    ~" approved, building it as flow ",
                    integer_to_binary(Id)
                ]);
            {error, Reason} ->
                shikisha_screen:reason(Reason);
            _ ->
                shikisha_screen:reason(unknown)
        end,
    act(Actions, Ui#{note := Note}, Client);
act([{flow, #{kind := conduct}} = Action | Actions], Ui, Client) ->
    case shikisha_client:call(Client, Action) of
        {ok, Id} when is_integer(Id) ->
            Note = <<"conductor started as flow ", (integer_to_binary(Id))/binary>>,
            act(Actions, conductor(Client, Id, Ui#{note := Note}), Client);
        {error, Reason} ->
            act(Actions, Ui#{note := shikisha_screen:reason(Reason)}, Client);
        _ ->
            act(Actions, Ui#{note := shikisha_screen:reason(unknown)}, Client)
    end;
act([{flow, _} = Action | Actions], Ui, Client) ->
    Note =
        case shikisha_client:call(Client, Action) of
            {ok, Id} when is_integer(Id) -> <<"flow ", (integer_to_binary(Id))/binary, " started">>;
            {error, Reason} -> shikisha_screen:reason(Reason);
            _ -> shikisha_screen:reason(unknown)
        end,
    act(Actions, Ui#{note := Note}, Client);
act([Action | Actions], Ui, Client) ->
    case shikisha_client:call(Client, Action) of
        {ok, Id} when is_integer(Id) -> act(Actions, shikisha_screen:select(Id, Ui), Client);
        {error, Reason} -> act(Actions, Ui#{note := shikisha_screen:reason(Reason)}, Client);
        _ -> act(Actions, Ui, Client)
    end;
act([], Ui, _Client) ->
    Ui.

%% The conductor's session is selected, so that the operator talks to it.
conductor(Client, Id, Ui) ->
    case shikisha_client:call(Client, flows) of
        Flows when is_list(Flows) ->
            case
                [Session || #{id := Flow, sessions := #{author := Session}} <- Flows, Flow =:= Id]
            of
                [Session | _] when is_integer(Session) -> shikisha_screen:select(Session, Ui);
                _ -> Ui
            end;
        _ ->
            Ui
    end.

decided(Id, approve) ->
    <<"flow ", (integer_to_binary(Id))/binary, " approved">>;
decided(Id, {reject, _}) ->
    <<"flow ", (integer_to_binary(Id))/binary, " rejected">>;
decided(Id, {back, _}) ->
    <<"flow ", (integer_to_binary(Id))/binary, " sent back">>;
decided(Id, {size, Size}) ->
    <<"flow ", (integer_to_binary(Id))/binary, " builds at ", (atom_to_binary(Size))/binary>>.

%% `o` leaves the alternate screen and writes the log there; the next key comes
%% back to it.
shown(
    _Before,
    #{ui := #{mode := transcript, selected := Id} = Ui, client := Client, kept := Kept} = State
) ->
    case log(Client, Id, Kept) of
        {Id, First, Lines} = Log ->
            ok = io:put_chars([?OUT, shikisha_screen:transcript(Id, First, Lines)]),
            State#{kept := Log};
        Log ->
            State#{
                ui := Ui#{mode := normal, note := ~"the log of this session could not be read"},
                kept := Log
            }
    end;
shown(#{mode := transcript}, State) ->
    ok = io:put_chars(?ENTER),
    State;
shown(_Before, State) ->
    State.

render(#{ui := #{mode := transcript}} = State) ->
    State;
render(#{ui := Ui, client := Client, seen := Seen, kept := Kept} = State) ->
    #{sessions := Sessions} = Status = status(Client),
    Flows = flows(Status),
    #{selected := Selected} = Settled = shikisha_screen:settle(Ui, Sessions),
    Log = log(Client, Selected, Kept),
    File = file(Client, Settled, maps:get(file, State)),
    Logged = Status#{log => lines(Log), first => first(Log)},
    View =
        case File of
            none -> Logged;
            _ -> Logged#{file => File}
        end,
    Size = {dimension(io:columns(), 80), dimension(io:rows(), 24)},
    Sought = shikisha_screen:seek(Settled, View, Size),
    Rings =
        shikisha_screen:rings(Sought, Seen, Sessions) orelse
            (maps:get(bell, Sought) andalso shikisha_screen:called(maps:get(flows, State), Flows)),
    Bell = [?BELL || Rings],
    {Title, Titled} = title(shikisha_screen:waiting(Sought), maps:get(title, State)),
    Beat = erlang:system_time(millisecond) div ?SPIN_MS,
    Frame = shikisha_screen:paint(shikisha_screen:frame(Sought#{beat := Beat}, View, Size)),
    ok = io:put_chars([Bell, Title, ?FRAME_START, Frame, ?FRAME_END]),
    spin(Sought, Sessions, State#{
        ui := Sought, seen := Sessions, flows := Flows, title := Titled, kept := Log, file := File
    }).

%% The file the flow view shows, asked for once: a flow writes each file
%% once, under a name of its own.
file(_Client, #{mode := {flow, Id, Name, _}}, {Id, Name, _} = Kept) ->
    Kept;
file(Client, #{mode := {flow, Id, Name, _}}, _Kept) when Name =/= <<>> ->
    {Id, Name, shikisha_client:call(Client, {flow_file, Id, Name})};
file(_Client, _Ui, _Kept) ->
    none.

flows(#{flows := Flows}) when is_list(Flows) -> Flows;
flows(_Status) -> [].

%% The window title says how many things wait on the operator, and is
%% written only when that changes. It holds a number and nothing a session
%% wrote.
-spec title(non_neg_integer(), non_neg_integer() | none) -> {iodata(), non_neg_integer()}.
title(Waiting, Waiting) ->
    {[], Waiting};
title(0, _Was) ->
    {~"\e]0;shikisha\a", 0};
title(Waiting, _Was) ->
    {[~"\e]0;shikisha · ", integer_to_binary(Waiting), ~" waiting\a"], Waiting}.

%% While a session works its spinner moves, so the frame is drawn again
%% every ?SPIN_MS, and only then.
spin(_Ui, Sessions, #{spin := false} = State) ->
    case [Id || #{id := Id, state := working} <- Sessions] of
        [_ | _] ->
            _ = erlang:send_after(?SPIN_MS, self(), spin),
            State#{spin := true};
        [] ->
            State
    end;
spin(_Ui, _Sessions, State) ->
    State.

status(Client) ->
    case shikisha_client:call(Client, status) of
        #{sessions := _} = Status -> Status;
        {error, _} -> #{sessions => [], free_mb => undefined, now => 0, flows => []}
    end.

%% The console keeps the log of the selected session and asks only for the
%% lines it does not have.
log(_Client, undefined, _Kept) ->
    none;
log(Client, Id, Kept) ->
    Since = shikisha_screen:since(Id, Kept),
    shikisha_screen:kept(Id, Kept, Since, tail(Client, Id, Since)).

%% What a daemon sends is checked by `shikisha_screen:kept/4`.
tail(Client, Id, Since) ->
    shikisha_client:call(Client, {log, Id, Since}).

lines({_Id, _First, Lines}) -> Lines;
lines(none) -> [].

first({_Id, First, _Lines}) -> First;
first(none) -> 0.

dimension({ok, Size}, _Default) -> Size;
dimension({error, _}, Default) -> Default.
