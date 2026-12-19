-module(shikisha_session_sup).
-behaviour(supervisor).

-export([start_link/0, start/1, stop/1, pids/0]).
-export([init/1]).

-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec start(shikisha_session:opts()) -> {ok, pid()} | {error, term()}.
start(Opts) ->
    case supervisor:start_child(?MODULE, [Opts]) of
        {ok, Pid} when is_pid(Pid) -> {ok, Pid};
        {error, Reason} -> {error, Reason}
    end.

-spec stop(pid()) -> ok.
stop(Pid) ->
    _ = supervisor:terminate_child(?MODULE, Pid),
    ok.

-spec pids() -> [pid()].
pids() ->
    [Pid || {_, Pid, _, _} <- supervisor:which_children(?MODULE), is_pid(Pid)].

init([]) ->
    Flags = #{strategy => simple_one_for_one, intensity => 5, period => 10},
    Child = #{
        id => shikisha_session,
        start => {shikisha_session, start_link, []},
        restart => temporary,
        shutdown => 5000
    },
    {ok, {Flags, [Child]}}.
