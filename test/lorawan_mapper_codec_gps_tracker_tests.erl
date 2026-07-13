-module(lorawan_mapper_codec_gps_tracker_tests).
-include_lib("eunit/include/eunit.hrl").

-define(ASSERT_CLOSE(Expected, Actual), ?assert(abs((Expected) - (Actual)) < 1.0e-6)).

decode_valid_fix_test() ->
    Lat = 523520000,
    Lon = 133880000,
    Bin = <<Lat:32/little-signed, Lon:32/little-signed, 34:16/little-signed, 9:8, 1:8>>,
    {ok, Map} = lorawan_mapper_codec_gps_tracker:decode(Bin),
    ?ASSERT_CLOSE(52.352, maps:get(latitude, Map)),
    ?ASSERT_CLOSE(13.388, maps:get(longitude, Map)),
    ?assertEqual(34, maps:get(altitude_m, Map)),
    ?assertEqual(9, maps:get(satellites, Map)),
    ?assertEqual(true, maps:get(fix_valid, Map)).

decode_invalid_fix_flag_test() ->
    Bin = <<0:32/signed, 0:32/signed, 0:16/signed, 0:8, 0:8>>,
    {ok, Map} = lorawan_mapper_codec_gps_tracker:decode(Bin),
    ?assertEqual(false, maps:get(fix_valid, Map)).

decode_negative_coordinates_test() ->
    Lat = -523520000,
    Lon = -1338800,
    Bin = <<Lat:32/little-signed, Lon:32/little-signed, 0:16/signed, 5:8, 1:8>>,
    {ok, Map} = lorawan_mapper_codec_gps_tracker:decode(Bin),
    ?ASSERT_CLOSE(-52.352, maps:get(latitude, Map)),
    ?ASSERT_CLOSE(-0.13388, maps:get(longitude, Map)).

decode_wrong_length_too_short_test() ->
    ?assertEqual({error, invalid_length}, lorawan_mapper_codec_gps_tracker:decode(<<1, 2, 3>>)).

decode_wrong_length_too_long_test() ->
    Valid = <<0:32/signed, 0:32/signed, 0:16/signed, 0:8, 1:8>>,
    Bin = <<Valid/binary, 99:8>>,
    ?assertEqual({error, invalid_length}, lorawan_mapper_codec_gps_tracker:decode(Bin)).
