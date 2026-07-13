%% Behaviour for payload codecs. A codec module is registered per fPort in
%% sys.config (fport_codecs), see lorawan_mapper_uplink.
-module(lorawan_mapper_codec).

-callback decode(binary()) -> {ok, map()} | {error, term()}.
