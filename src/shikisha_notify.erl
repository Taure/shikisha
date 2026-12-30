-module(shikisha_notify).
-behaviour(gen_server).

%% Tells the operator of each request and gate that comes to wait on them, by
%% the command the `notify` setting names: the console shows what waits only
%% while it is open. The command is run by its full path without a shell,
%% with a title and a body as its last two arguments, at most once a second.
%% They say what waits and where, never what an agent wrote: a notification
%% can be shown on a locked screen and kept in a history, and a program may
%% read it as markup.

-include_lib("kernel/include/logger.hrl").

-export([start_link/0, message/1, run/3]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2]).

-define(SETTLE_MS, 1000).
-define(FLOW_MS, 500).
-define(RUN_MS, 10000).
-define(OUT_MAX, 4096).
-define(LISTED, 3).
-define(TEXT_CHARS, 160).

-type state() :: #{seen := [term()], timer := reference() | none}.

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec init([]) -> {ok, state(), {continue, seed}}.
init([]) ->
    ok = pg:join(shikisha, watchers, self()),
    {ok, #{seen => [], timer => none}, {continue, seed}}.

%% What waits when the daemon starts is the console's to show, not news.
-spec handle_continue(seed, state()) -> {noreply, state()}.
handle_continue(seed, State) ->
    {_Answered, Entries} = waiting(),
    {noreply, State#{seen := [Key || #{news := Key} <- Entries]}}.

-spec handle_call(term(), gen_server:from(), state()) -> {reply, {error, unknown}, state()}.
handle_call(_Request, _From, State) ->
    {reply, {error, unknown}, State}.

-spec handle_cast(term(), state()) -> {noreply, state()}.
handle_cast(_Request, State) ->
    {noreply, State}.

-spec handle_info(term(), state()) -> {noreply, state()}.
handle_info({shikisha, _Id, _What}, State) ->
    {noreply, settle(State)};
handle_info({shikisha_flow, _Id, _What}, State) ->
    {noreply, settle(State)};
handle_info(check, State) ->
    {noreply, checked(State#{timer := none})};
handle_info(_Message, State) ->
    {noreply, State}.

settle(#{timer := none} = State) ->
    State#{timer := erlang:send_after(?SETTLE_MS, self(), check)};
settle(State) ->
    State.

%% What a session or flow that did not answer this time had waiting is
%% still seen, so that it is not told again when it answers.
checked(#{seen := Seen} = State) ->
    {Answered, Entries} = waiting(),
    New = [Entry || #{news := Key} = Entry <- Entries, not lists:member(Key, Seen)],
    case {message(New), application:get_env(shikisha, notify)} of
        {{Title, Body}, {ok, Command}} ->
            _ = spawn(?MODULE, run, [Command, Title, Body]),
            ok;
        _ ->
            ok
    end,
    Kept = [Key || Key <- Seen, not lists:member(owner(Key), Answered)],
    State#{seen := Kept ++ [Key || #{news := Key} <- Entries]}.

%% Requests and gates: a finished turn or a flow waiting for a session is
%% the console's to show. A request is news by its own name, so that a
%% second one of a session is told as well.
waiting() ->
    Sessions = shikisha:sessions(),
    Flows = shikisha_flows:list(?FLOW_MS),
    Answered =
        [{session, Id} || #{id := Id} <- Sessions] ++ [{flow, Id} || #{id := Id} <- Flows],
    Entries = [
        Entry#{news => news(Key, Sessions)}
     || #{key := {Kind, _} = Key} = Entry <- shikisha_screen:entries(
            #{sessions => Sessions, flows => Flows}
        ),
        Kind =:= request orelse Kind =:= gate
    ],
    {Answered, Entries}.

news({request, Id}, Sessions) ->
    case [Request || #{id := Other, pending := [#{id := Request} | _]} <- Sessions, Other =:= Id] of
        [Request | _] -> {request, Id, Request};
        [] -> {request, Id, none}
    end;
news(Key, _Sessions) ->
    Key.

owner({request, Id, _Request}) -> {session, Id};
owner({gate, Id}) -> {flow, Id};
owner(Key) -> Key.

%% The title and body of a notification of `New`, or none when nothing is
%% new.
-spec message([map()]) -> {binary(), binary()} | none.
message([]) ->
    none;
message([#{where := Where} = Entry]) ->
    {<<"shikisha: ", (brief(Entry))/binary>>, unflagged(cut(Where))};
message(New) ->
    Title = iolist_to_binary(io_lib:format("shikisha: ~b things wait on you", [length(New)])),
    [First | Rest] = [
        <<(brief(Entry))/binary, " in ", (cut(Where))/binary>>
     || #{where := Where} = Entry <- lists:sublist(New, ?LISTED)
    ],
    {Title, unflagged(iolist_to_binary([First | [[~"\n", Line] || Line <- Rest]]))}.

brief(#{key := {request, Id}}) -> iolist_to_binary(io_lib:format("session ~b asks", [Id]));
brief(#{key := {gate, Id}}) -> iolist_to_binary(io_lib:format("flow ~b is at its gate", [Id]));
brief(_Entry) -> ~"something waits".

%% A directory as text a notifier shows as it is: no control characters
%% and nothing it could read as markup.
-spec cut(term()) -> binary().
cut(Text) when is_binary(Text) ->
    Plain = re:replace(shikisha_screen:safe(Text), ~"[<>&]", ~" ", [global, {return, binary}]),
    case string:slice(Plain, 0, ?TEXT_CHARS) of
        Cut when is_binary(Cut) -> Cut;
        _ -> <<>>
    end;
cut(_Text) ->
    <<>>.

%% Never an argument a notifier could read as one of its options.
unflagged(<<"-", _/binary>> = Text) -> <<" ", Text/binary>>;
unflagged(Text) -> Text.

-spec run([string()], binary(), binary()) -> ok.
run([Program | Args], Title, Body) ->
    Given = Args ++ [chars(Title), chars(Body)],
    try shikisha_admission:exited(Program, Given, ?OUT_MAX, ?RUN_MS) of
        {ok, 0, _} -> ok;
        {ok, Status, _} -> ?LOG_WARNING(#{msg => notify_failed, status => Status});
        undefined -> ?LOG_WARNING(#{msg => notify_failed, status => none})
    catch
        _:_ -> ?LOG_WARNING(#{msg => notify_failed, status => crashed})
    end,
    ok;
run([], _Title, _Body) ->
    ok.

chars(Text) ->
    case unicode:characters_to_list(Text) of
        Chars when is_list(Chars) -> Chars;
        _ -> []
    end.
