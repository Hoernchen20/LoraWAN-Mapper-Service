-module(lorawan_mapper_uplink_tests).
-include_lib("eunit/include/eunit.hrl").

valid_envelope() ->
    #{
        <<"deviceInfo">> => #{
            <<"devEui">> => <<"aabbccddeeff0011">>,
            <<"deviceName">> => <<"tracker-1">>,
            <<"applicationId">> => <<"1">>
        },
        <<"fPort">> => 2,
        <<"fCnt">> => 42,
        <<"data">> => base64:encode(<<0:32/signed, 0:32/signed, 0:16/signed, 5:8, 1:8>>),
        <<"rxInfo">> => [
            #{<<"gatewayId">> => <<"gw-1">>, <<"rssi">> => -80, <<"snr">> => 7.5},
            #{<<"gatewayId">> => <<"gw-2">>, <<"rssi">> => -95, <<"snr">> => 2.0}
        ],
        <<"time">> => <<"2024-01-01T12:00:00Z">>
    }.

validate_envelope_valid_test() ->
    {ok, Parsed} = lorawan_mapper_uplink:validate_envelope(valid_envelope()),
    ?assertEqual(<<"aabbccddeeff0011">>, maps:get(dev_eui, Parsed)),
    ?assertEqual(2, maps:get(f_port, Parsed)),
    ?assertEqual(42, maps:get(f_cnt, Parsed)).

validate_envelope_missing_dev_eui_test() ->
    Envelope = maps:remove(<<"deviceInfo">>, valid_envelope()),
    ?assertEqual({error, invalid_envelope}, lorawan_mapper_uplink:validate_envelope(Envelope)).

validate_envelope_empty_rx_info_test() ->
    Envelope = (valid_envelope())#{<<"rxInfo">> => []},
    ?assertEqual({error, invalid_envelope}, lorawan_mapper_uplink:validate_envelope(Envelope)).

validate_envelope_missing_data_test() ->
    Envelope = maps:remove(<<"data">>, valid_envelope()),
    ?assertEqual({error, invalid_envelope}, lorawan_mapper_uplink:validate_envelope(Envelope)).

validate_envelope_non_integer_fport_test() ->
    Envelope = (valid_envelope())#{<<"fPort">> => <<"2">>},
    ?assertEqual({error, invalid_envelope}, lorawan_mapper_uplink:validate_envelope(Envelope)).

decode_payload_unknown_fport_test() ->
    application:set_env(lorawan_mapper, fport_codecs, #{2 => lorawan_mapper_codec_gps_tracker}),
    ?assertEqual(skip, lorawan_mapper_uplink:decode_payload(99, base64:encode(<<1, 2, 3>>))).

decode_payload_known_fport_test() ->
    application:set_env(lorawan_mapper, fport_codecs, #{2 => lorawan_mapper_codec_gps_tracker}),
    Bin = <<0:32/signed, 0:32/signed, 0:16/signed, 5:8, 1:8>>,
    {ok, Map} = lorawan_mapper_uplink:decode_payload(2, base64:encode(Bin)),
    ?assertEqual(true, maps:get(fix_valid, Map)).

decode_payload_invalid_base64_test() ->
    application:set_env(lorawan_mapper, fport_codecs, #{2 => lorawan_mapper_codec_gps_tracker}),
    ?assertMatch({error, invalid_base64}, lorawan_mapper_uplink:decode_payload(2, <<"not base64!!">>)).

extract_rx_info_best_values_test() ->
    RxInfo = [
        #{<<"gatewayId">> => <<"gw-1">>, <<"rssi">> => -95, <<"snr">> => 2.0},
        #{<<"gatewayId">> => <<"gw-2">>, <<"rssi">> => -80, <<"snr">> => 7.5,
          <<"location">> => #{<<"latitude">> => 52.0, <<"longitude">> => 13.0, <<"altitude">> => 40}}
    ],
    {Receptions, BestRssi, BestSnr, Count} = lorawan_mapper_uplink:extract_rx_info(RxInfo),
    ?assertEqual(2, Count),
    ?assertEqual(-80, BestRssi),
    ?assertEqual(7.5, BestSnr),
    [GW2] = [R || R <- Receptions, maps:get(gateway_id, R) =:= <<"gw-2">>],
    ?assertEqual(52.0, maps:get(gw_latitude, GW2)),
    ?assertEqual(40, maps:get(gw_altitude_m, GW2)).

extract_rx_info_missing_gateway_id_filtered_test() ->
    RxInfo = [#{<<"rssi">> => -80}],
    {Receptions, _BestRssi, _BestSnr, Count} = lorawan_mapper_uplink:extract_rx_info(RxInfo),
    ?assertEqual(0, Count),
    ?assertEqual([], Receptions).

parse_time_valid_test() ->
    ?assertEqual({{2024, 1, 1}, {12, 0, 0}}, lorawan_mapper_uplink:parse_time(<<"2024-01-01T12:00:00Z">>)).

parse_time_invalid_falls_back_test() ->
    ?assertMatch({{_, _, _}, {_, _, _}}, lorawan_mapper_uplink:parse_time(<<"not-a-time">>)).
