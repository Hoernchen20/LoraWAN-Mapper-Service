%% Processes a raw MQTT uplink payload (ChirpStack v4 "up" event):
%% validate the JSON envelope, look up the matching payload codec by fPort
%% (see sys.config: fport_codecs), check GPS fix validity, and write the
%% result including gateway reception data to Postgres.
%%
%% Invalid/unexpected messages are dropped and logged - the calling process
%% (lorawan_mapper_mqtt) is never crashed.
-module(lorawan_mapper_uplink).

-export([handle/2]).
%% exported for EUnit tests (pure functions, no side effects)
-export([validate_envelope/1, decode_payload/2, extract_rx_info/1, parse_time/1]).

-spec handle(binary(), binary()) -> ok.
handle(Topic, Payload) ->
    case decode_envelope(Payload) of
        {ok, Envelope} ->
            process_envelope(Envelope);
        {error, Reason} ->
            logger:warning("lorawan_mapper_uplink: dropping message on ~s: ~p", [Topic, Reason]),
            ok
    end.

%% internal

decode_envelope(Payload) ->
    case decode_json(Payload) of
        {ok, Map} when is_map(Map) -> validate_envelope(Map);
        {ok, _NotAnObject} -> {error, envelope_not_an_object};
        {error, _} = Error -> Error
    end.

decode_json(Payload) ->
    try
        {ok, json:decode(Payload)}
    catch
        _:_ -> {error, invalid_json}
    end.

-spec validate_envelope(map()) -> {ok, map()} | {error, term()}.
validate_envelope(Map) ->
    DeviceInfo = maps:get(<<"deviceInfo">>, Map, undefined),
    RxInfo = maps:get(<<"rxInfo">>, Map, undefined),
    FPort = maps:get(<<"fPort">>, Map, undefined),
    Data = maps:get(<<"data">>, Map, undefined),
    case {DeviceInfo, RxInfo, FPort, Data} of
        {#{<<"devEui">> := DevEui}, RxList, FPortVal, DataVal}
          when is_binary(DevEui), is_list(RxList), RxList =/= [],
               is_integer(FPortVal), is_binary(DataVal) ->
            {ok, #{
                dev_eui => DevEui,
                device_name => maps:get(<<"deviceName">>, DeviceInfo, undefined),
                application_id => maps:get(<<"applicationId">>, DeviceInfo, undefined),
                f_port => FPortVal,
                f_cnt => maps:get(<<"fCnt">>, Map, undefined),
                data => DataVal,
                rx_info => RxList,
                time => maps:get(<<"time">>, Map, undefined)
            }};
        _ ->
            {error, invalid_envelope}
    end.

process_envelope(Envelope) ->
    #{
        dev_eui := DevEui, device_name := DeviceName, application_id := ApplicationId,
        f_port := FPort, f_cnt := FCnt, data := DataB64, rx_info := RxInfo, time := TimeBin
    } = Envelope,
    ok = case lorawan_mapper_db:upsert_device(DevEui, DeviceName, ApplicationId) of
        ok -> ok;
        {error, Reason} ->
            logger:error("lorawan_mapper_uplink: upsert_device failed for ~s: ~p", [DevEui, Reason]),
            ok
    end,
    case decode_payload(FPort, DataB64) of
        {ok, Decoded} ->
            store_uplink(DevEui, FPort, FCnt, TimeBin, RxInfo, Decoded);
        skip ->
            ok;
        {error, Reason2} ->
            logger:info("lorawan_mapper_uplink: payload decode failed for ~s (fPort ~p): ~p", [DevEui, FPort, Reason2]),
            ok
    end.

%% Look up the codec by fPort (sys.config: fport_codecs) and decode the
%% payload. `skip` means: no codec registered for this fPort, which is not
%% an error (e.g. keepalive uplinks on other fPorts).
-spec decode_payload(integer(), binary()) -> {ok, map()} | skip | {error, term()}.
decode_payload(FPort, DataB64) ->
    Codecs = application:get_env(lorawan_mapper, fport_codecs, #{}),
    case maps:get(FPort, Codecs, undefined) of
        undefined ->
            skip;
        CodecModule ->
            case safe_base64_decode(DataB64) of
                {ok, Bin} -> CodecModule:decode(Bin);
                {error, _} = Error -> Error
            end
    end.

safe_base64_decode(B64) ->
    try
        {ok, base64:decode(B64)}
    catch
        _:_ -> {error, invalid_base64}
    end.

store_uplink(DevEui, FPort, FCnt, TimeBin, RxInfo, Decoded) ->
    {GatewayReceptions, BestRssi, BestSnr, GatewayCount} = extract_rx_info(RxInfo),
    Uplink = #{
        dev_eui => DevEui,
        received_at => parse_time(TimeBin),
        f_cnt => FCnt,
        f_port => FPort,
        latitude => maps:get(latitude, Decoded, undefined),
        longitude => maps:get(longitude, Decoded, undefined),
        altitude_m => maps:get(altitude_m, Decoded, undefined),
        satellites => maps:get(satellites, Decoded, undefined),
        gps_fix_valid => maps:get(fix_valid, Decoded, false),
        best_rssi => BestRssi,
        best_snr => BestSnr,
        gateway_count => GatewayCount
    },
    case lorawan_mapper_db:insert_uplink(Uplink, GatewayReceptions) of
        {ok, _UplinkId} -> ok;
        {error, Reason} ->
            logger:error("lorawan_mapper_uplink: failed to store uplink for ~s: ~p", [DevEui, Reason]),
            ok
    end.

%% Extracts gateway ID/RSSI/SNR (+ optional gateway-reported location) for
%% each rxInfo entry, plus the maximum over all entries for the uplink row.
-spec extract_rx_info([map()]) -> {[map()], integer() | undefined, number() | undefined, non_neg_integer()}.
extract_rx_info(RxInfo) ->
    All = [rx_entry_to_map(E) || E <- RxInfo, is_map(E)],
    Receptions = [R || R <- All, maps:get(gateway_id, R) =/= undefined],
    Rssis = lists:filter(fun is_number/1, [maps:get(rssi, R) || R <- Receptions]),
    Snrs = lists:filter(fun is_number/1, [maps:get(snr, R) || R <- Receptions]),
    BestRssi = case Rssis of [] -> undefined; _ -> lists:max(Rssis) end,
    BestSnr = case Snrs of [] -> undefined; _ -> lists:max(Snrs) end,
    {Receptions, BestRssi, BestSnr, length(Receptions)}.

rx_entry_to_map(E) ->
    {GwLat, GwLon, GwAlt} = gateway_location(maps:get(<<"location">>, E, undefined)),
    #{
        gateway_id => maps:get(<<"gatewayId">>, E, undefined),
        rssi => num_or_undefined(maps:get(<<"rssi">>, E, undefined)),
        snr => num_or_undefined(maps:get(<<"snr">>, E, undefined)),
        gw_latitude => GwLat,
        gw_longitude => GwLon,
        gw_altitude_m => GwAlt
    }.

gateway_location(#{<<"latitude">> := Lat, <<"longitude">> := Lon} = Loc)
        when is_number(Lat), is_number(Lon) ->
    {Lat, Lon, num_or_undefined(maps:get(<<"altitude">>, Loc, undefined))};
gateway_location(_) ->
    {undefined, undefined, undefined}.

num_or_undefined(N) when is_number(N) -> N;
num_or_undefined(_) -> undefined.

%% RFC3339 timestamp from the network server, falling back to local time if
%% missing/unparsable.
-spec parse_time(binary() | term()) -> calendar:datetime().
parse_time(TimeBin) when is_binary(TimeBin) ->
    try
        Sec = calendar:rfc3339_to_system_time(TimeBin, [{unit, second}]),
        calendar:system_time_to_universal_time(Sec, second)
    catch
        _:_ -> calendar:universal_time()
    end;
parse_time(_) ->
    calendar:universal_time().
