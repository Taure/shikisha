-module(shikisha_sup).
-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    Flags = #{strategy => rest_for_one, intensity => 5, period => 10},
    Children =
        [
            #{id => pg, start => {pg, start_link, [shikisha]}},
            #{
                id => shikisha_session_sup,
                start => {shikisha_session_sup, start_link, []},
                type => supervisor
            }
        ] ++ server() ++
            [
                #{id => shikisha_fleet, start => {shikisha_fleet, start_link, []}},
                #{
                    id => shikisha_flow_sup,
                    start => {shikisha_flow_sup, start_link, []},
                    type => supervisor
                },
                #{id => shikisha_flows, start => {shikisha_flows, start_link, []}},
                #{id => shikisha_notify, start => {shikisha_notify, start_link, []}}
            ],
    {ok, {Flags, Children}}.

server() ->
    case application:get_env(shikisha, socket) of
        {ok, Path} -> [#{id => shikisha_server, start => {shikisha_server, start_link, [Path]}}];
        undefined -> []
    end.
