%% Decoder for the 12-byte GPS tracker payload of the LoraWAN-Mapper
%% (https://github.com/Hoernchen20/LoraWAN-Mapper), default fPort 2.
%% Little-endian: int32 lat (1e-7 deg), int32 lon (1e-7 deg), int16 alt (m),
%% uint8 satellites, uint8 flags (bit 0 = GPS fix valid).
-module(lorawan_mapper_codec_gps_tracker).
-behaviour(lorawan_mapper_codec).

-export([decode/1]).

-spec decode(binary()) -> {ok, map()} | {error, invalid_length}.
decode(<<Lat:32/little-signed, Lon:32/little-signed, Alt:16/little-signed, Sats:8, Flags:8>>) ->
    {ok, #{
        latitude => Lat / 1.0e7,
        longitude => Lon / 1.0e7,
        altitude_m => Alt,
        satellites => Sats,
        fix_valid => (Flags band 1) =:= 1
    }};
decode(_Other) ->
    {error, invalid_length}.
