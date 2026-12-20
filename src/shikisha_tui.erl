-module(shikisha_tui).
-behaviour(gen_server).

-export([run/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(ENTER, ~"\e[?1049h\e[?25l\e[?7l\e[?2004h\e[2J").
-define(LEAVE, ~"\e[?2004l\e[?7h\e[?25h\e[?1049l").
-define(BELL, ~"\a").
-define(PASTE_MAX, (1 bsl 20)).
-define(SETTLE_MS, 40).
-define(TICK_MS, 1000).

-spec run(pid()) -> ok.
run(Client) ->
    ok = shell:start_interactive({noshell, raw}),
    ok = io:setopts([binary, {encoding, unicode}]),
    ok = io:put_chars(?ENTER),
    {ok, Pid} = gen_server:start(?MODULE, Client, []),
    Ref = monitor(process, Pid),
    receive
        {'DOWN', Ref, process, Pid, _Reason} -> ok
    end,
    io:put_chars(?LEAVE).

init(Client) ->
    _ = shikisha_client:watch(Client),
    _ = monitor(process, Client),
    Tui = self(),
    _ = proc_lib:spawn_link(fun() -> read(Tui) end),
    _ = erlang:send_after(?TICK_MS, self(), tick),
    {ok, Here} = file:get_cwd(),
    Ui = shikisha_screen:new(utf8(Here), utf8(os:getenv("HOME", Here))),
    Rung = Ui#{bell := os:getenv("SHIKISHA_BELL", "on") =/= "off"},
    {ok, render(#{ui => Rung, due => false, client => Client, unread => <<>>, seen => []})}.

handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast(_Request, State) ->
    {noreply, State}.

handle_info({input, eof}, State) ->
    {stop, normal, State};
handle_info({'DOWN', _Ref, process, Client, _Reason}, #{client := Client} = State) ->
    {stop, normal, State};
handle_info({input, Typed}, #{ui := Ui, client := Client, unread := Unread} = State) ->
    {Keys, Rest} = shikisha_screen:keys(<<Unread/binary, Typed/binary>>),
    case press(Keys, Ui, Client) of
        quit -> {stop, normal, State};
        Next -> {noreply, render(State#{ui := Next, unread := unfinished(Rest)})}
    end;
handle_info({shikisha, _Id, _Event}, #{due := false} = State) ->
    _ = erlang:send_after(?SETTLE_MS, self(), render),
    {noreply, State#{due := true}};
handle_info(render, State) ->
    {noreply, render(State#{due := false})};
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
            Tui ! {input, unicode:characters_to_binary(Typed)},
            read(Tui);
        _ ->
            Tui ! {input, eof}
    end.

%% A paste that never ends is dropped instead of growing without bound.
unfinished(Rest) when byte_size(Rest) > ?PASTE_MAX -> <<>>;
unfinished(Rest) -> Rest.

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
act([Action | Actions], Ui, Client) ->
    case shikisha_client:call(Client, Action) of
        {ok, Id} when is_integer(Id) -> act(Actions, Ui#{selected := Id, scroll := 0}, Client);
        {error, Reason} -> act(Actions, Ui#{note := shikisha_screen:reason(Reason)}, Client);
        _ -> act(Actions, Ui, Client)
    end;
act([], Ui, _Client) ->
    Ui.

render(#{ui := Ui, client := Client, seen := Seen} = State) ->
    #{sessions := Sessions} = Status = status(Client),
    #{selected := Selected} = Settled = shikisha_screen:settle(Ui, Sessions),
    View = Status#{log => log(Client, Selected)},
    Size = {dimension(io:columns(), 80), dimension(io:rows(), 24)},
    #{bell := Rings} = Sought = shikisha_screen:seek(Settled, View, Size),
    Bell = [?BELL || Rings andalso shikisha_screen:alert(Seen, Sessions)],
    ok = io:put_chars([Bell, shikisha_screen:paint(shikisha_screen:frame(Sought, View, Size))]),
    State#{ui := Sought, seen := Sessions}.

status(Client) ->
    case shikisha_client:call(Client, status) of
        #{sessions := _} = Status -> Status;
        {error, _} -> #{sessions => [], free_mb => undefined, now => 0}
    end.

log(_Client, undefined) ->
    [];
log(Client, Id) ->
    case shikisha_client:call(Client, {log, Id}) of
        Lines when is_list(Lines) -> Lines;
        {error, _} -> []
    end.

dimension({ok, Size}, _Default) -> Size;
dimension({error, _}, Default) -> Default.
