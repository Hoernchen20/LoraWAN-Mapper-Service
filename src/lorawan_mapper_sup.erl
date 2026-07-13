-module(lorawan_mapper_sup).
-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    SupFlags = #{
        strategy => one_for_one,
        intensity => 5,
        period => 60
    },
    %% lorawan_mapper_db first, so the DB connection is up before
    %% lorawan_mapper_mqtt starts processing uplinks.
    Children = [
        #{
            id => lorawan_mapper_db,
            start => {lorawan_mapper_db, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [lorawan_mapper_db]
        },
        #{
            id => lorawan_mapper_mqtt,
            start => {lorawan_mapper_mqtt, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [lorawan_mapper_mqtt]
        }
    ],
    {ok, {SupFlags, Children}}.
