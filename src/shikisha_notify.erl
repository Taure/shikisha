-module(shikisha_notify).
-behaviour(gen_server).

%% Tells the operator of each request and gate that comes to wait on them, by
%% the command the `notify` setting names: the console shows what waits only
%% while it is open. The command is run by its full path without a shell,
%% with a title and a body as its last two arguments, at most once a second.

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
    {noreply, State#{seen := [Key || #{key := Key} <- waiting()]}}.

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

checked(#{seen := Seen} = State) ->
    Entries = waiting(),
    New = [Entry || #{key := Key} = Entry <- Entries, not lists:member(Key, Seen)],
    case {message(New), application:get_env(shikisha, notify)} of
        {{Title, Body}, {ok, Command}} ->
            _ = spawn(?MODULE, run, [Command, Title, Body]),
            ok;
        _ ->
            ok
    end,
    State#{seen := [Key || #{key := Key} <- Entries]}.

%% Requests and gates: a finished turn or a flow waiting for a session is
%% the console's to show.
waiting() ->
    View = #{sessions => shikisha:sessions(), flows => shikisha_flows:list(?FLOW_MS)},
    [
        Entry
     || #{key := {Kind, _}} = Entry <- shikisha_screen:entries(View),
        Kind =:= request orelse Kind =:= gate
    ].

%% The title and body of a notification of `New`, or none when nothing is
%% new.
-spec message([map()]) -> {binary(), binary()} | none.
message([]) ->
    none;
message([#{text := Text, where := Where}]) ->
    {~"shikisha: waits on you", iolist_to_binary([cut(Text), $\n, cut(Where)])};
message(New) ->
    Title = iolist_to_binary(io_lib:format("shikisha: ~b things wait on you", [length(New)])),
    [First | Rest] = [cut(Text) || #{text := Text} <- lists:sublist(New, ?LISTED)],
    {Title, iolist_to_binary([First | [[~"\n", Line] || Line <- Rest]])}.

-spec cut(term()) -> binary().
cut(Text) when is_binary(Text) ->
    case string:slice(shikisha_screen:safe(Text), 0, ?TEXT_CHARS) of
        Cut when is_binary(Cut) -> Cut;
        _ -> <<>>
    end;
cut(_Text) ->
    <<>>.

-spec run([string()], binary(), binary()) -> ok.
run([Program | Args], Title, Body) ->
    Given = Args ++ [chars(Title), chars(Body)],
    case shikisha_admission:exited(Program, Given, ?OUT_MAX, ?RUN_MS) of
        {ok, 0, _} -> ok;
        {ok, Status, _} -> ?LOG_WARNING(#{msg => notify_failed, status => Status});
        undefined -> ?LOG_WARNING(#{msg => notify_failed, status => none})
    end,
    ok;
run([], _Title, _Body) ->
    ok.

chars(Text) ->
    case unicode:characters_to_list(Text) of
        Chars when is_list(Chars) -> Chars;
        _ -> []
    end.
