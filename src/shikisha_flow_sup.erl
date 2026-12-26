-module(shikisha_flow_sup).
-behaviour(supervisor).

-export([start_link/0, start/2, pids/0]).
-export([init/1]).

-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec start(shikisha_flow:id(), shikisha_flow:opts()) -> supervisor:startchild_ret().
start(Id, Opts) ->
    supervisor:start_child(?MODULE, [Id, Opts]).

-spec pids() -> [pid()].
pids() ->
    [Pid || {_, Pid, _, _} <- supervisor:which_children(?MODULE), is_pid(Pid)].

init([]) ->
    Flags = #{strategy => simple_one_for_one, intensity => 10, period => 10},
    Child = #{
        id => shikisha_flow,
        start => {shikisha_flow, start_link, []},
        restart => temporary
    },
    {ok, {Flags, [Child]}}.
