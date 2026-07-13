-module(lorawan_mapper_app).
-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    lorawan_mapper_sup:start_link().

stop(_State) ->
    ok.
