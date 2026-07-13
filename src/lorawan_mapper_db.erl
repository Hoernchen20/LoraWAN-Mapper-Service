%% Holds the Postgres connection, applies the schema idempotently, and
%% offers upsert_device/3 and insert_uplink/2 for the uplink handler.
%% Connection loss is monitored by this module itself and reconnected with
%% a fixed backoff, instead of relying on supervisor restarts.
-module(lorawan_mapper_db).
-behaviour(gen_server).

-export([start_link/0]).
-export([upsert_device/3, insert_uplink/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(DEFAULT_RECONNECT_MS, 5000).

-record(state, {conn :: pid() | undefined, config :: map(), reconnect_ms :: pos_integer()}).

%% API

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec upsert_device(binary(), binary() | undefined, binary() | undefined) -> ok | {error, term()}.
upsert_device(DevEui, DeviceName, ApplicationId) ->
    gen_server:call(?MODULE, {upsert_device, DevEui, DeviceName, ApplicationId}, 10000).

-spec insert_uplink(map(), [map()]) -> {ok, integer()} | {error, term()}.
insert_uplink(Uplink, GatewayReceptions) ->
    gen_server:call(?MODULE, {insert_uplink, Uplink, GatewayReceptions}, 10000).

%% gen_server callbacks

init([]) ->
    %% epgsql:connect/1 links the internal connection process to its caller.
    %% Without trap_exit, that process dying (e.g. connection refused, or a
    %% later connection loss) delivers an untrapped EXIT signal that kills
    %% this gen_server outright - bypassing any try/catch and the reconnect
    %% backoff below. Trapping turns it into a normal {'EXIT', ...} message.
    process_flag(trap_exit, true),
    {ok, Config} = application:get_env(lorawan_mapper, postgres),
    ReconnectMs = maps:get(reconnect_interval_ms, Config, ?DEFAULT_RECONNECT_MS),
    self() ! connect,
    {ok, #state{conn = undefined, config = Config, reconnect_ms = ReconnectMs}}.

handle_call(_Msg, _From, State = #state{conn = undefined}) ->
    {reply, {error, not_connected}, State};
handle_call({upsert_device, DevEui, DeviceName, ApplicationId}, _From, State = #state{conn = Conn}) ->
    Reply = do_upsert_device(Conn, DevEui, DeviceName, ApplicationId),
    {reply, Reply, State};
handle_call({insert_uplink, Uplink, GatewayReceptions}, _From, State = #state{conn = Conn}) ->
    Reply = do_insert_uplink(Conn, Uplink, GatewayReceptions),
    {reply, Reply, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(connect, State = #state{config = Config, reconnect_ms = ReconnectMs}) ->
    case do_connect(Config) of
        {ok, Conn} ->
            _ = erlang:monitor(process, Conn),
            case apply_schema(Conn) of
                ok ->
                    logger:info("lorawan_mapper_db connected and schema applied"),
                    {noreply, State#state{conn = Conn}};
                {error, Reason} ->
                    logger:error("lorawan_mapper_db schema apply failed: ~p", [Reason]),
                    epgsql:close(Conn),
                    erlang:send_after(ReconnectMs, self(), connect),
                    {noreply, State#state{conn = undefined}}
            end;
        {error, Reason} ->
            logger:error("lorawan_mapper_db connect failed: ~p, retrying in ~pms", [Reason, ReconnectMs]),
            erlang:send_after(ReconnectMs, self(), connect),
            {noreply, State#state{conn = undefined}}
    end;
handle_info({'DOWN', _Ref, process, Conn, Reason}, State = #state{conn = Conn, reconnect_ms = ReconnectMs}) ->
    logger:warning("lorawan_mapper_db connection lost: ~p, reconnecting in ~pms", [Reason, ReconnectMs]),
    erlang:send_after(ReconnectMs, self(), connect),
    {noreply, State#state{conn = undefined}};
handle_info(_Msg, State) ->
    {noreply, State}.

%% internal

%% epgsql:connect/1 does not always return {error, Reason} on failure -
%% a refused TCP connect crashes the internal epgsql_sock process while it
%% is still handling our synchronous call, which re-raises as an exit in
%% this process. Wrapped here so connection failures never crash
%% lorawan_mapper_db and bypass the reconnect backoff below.
do_connect(Config) ->
    #{host := Host, port := Port, database := Db, username := User, password := Pass} = Config,
    Ssl = maps:get(ssl, Config, false),
    try
        epgsql:connect(#{
            host => Host,
            port => Port,
            username => User,
            password => Pass,
            database => Db,
            ssl => Ssl,
            timeout => 5000
        })
    catch
        Class:Reason -> {error, {Class, Reason}}
    end.

apply_schema(Conn) ->
    Path = filename:join([code:priv_dir(lorawan_mapper), "sql", "001_schema.sql"]),
    {ok, Sql} = file:read_file(Path),
    Results = epgsql:squery(Conn, binary_to_list(Sql)),
    ResultList = case is_list(Results) of true -> Results; false -> [Results] end,
    Errors = [E || E = {error, _} <- ResultList],
    case Errors of
        [] -> ok;
        [FirstError | _] -> FirstError
    end.

do_upsert_device(Conn, DevEui, DeviceName, ApplicationId) ->
    case epgsql:equery(Conn,
        "INSERT INTO devices (dev_eui, device_name, application_id) VALUES ($1, $2, $3) "
        "ON CONFLICT (dev_eui) DO UPDATE SET "
        "last_seen = now(), device_name = EXCLUDED.device_name, application_id = EXCLUDED.application_id",
        [DevEui, DeviceName, ApplicationId]) of
        {ok, _Count} -> ok;
        {error, _} = Error -> Error
    end.

do_insert_uplink(Conn, Uplink, GatewayReceptions) ->
    Result = epgsql:with_transaction(Conn, fun(C) ->
        {ok, _Count, _Cols, [{UplinkId}]} = epgsql:equery(C,
            "INSERT INTO uplinks "
            "(dev_eui, received_at, f_cnt, f_port, latitude, longitude, altitude_m, "
            " satellites, gps_fix_valid, best_rssi, best_snr, gateway_count) "
            "VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12) RETURNING id",
            [
                maps:get(dev_eui, Uplink),
                maps:get(received_at, Uplink),
                maps:get(f_cnt, Uplink, undefined),
                maps:get(f_port, Uplink, undefined),
                maps:get(latitude, Uplink, undefined),
                maps:get(longitude, Uplink, undefined),
                maps:get(altitude_m, Uplink, undefined),
                maps:get(satellites, Uplink, undefined),
                maps:get(gps_fix_valid, Uplink),
                maps:get(best_rssi, Uplink, undefined),
                maps:get(best_snr, Uplink, undefined),
                maps:get(gateway_count, Uplink, undefined)
            ]),
        lists:foreach(fun(GW) -> insert_gateway_reception(C, UplinkId, GW) end, GatewayReceptions),
        UplinkId
    end),
    case Result of
        {rollback, Reason} -> {error, Reason};
        UplinkId -> {ok, UplinkId}
    end.

insert_gateway_reception(Conn, UplinkId, GW) ->
    {ok, _Count} = epgsql:equery(Conn,
        "INSERT INTO gateway_receptions "
        "(uplink_id, gateway_id, rssi, snr, gw_latitude, gw_longitude, gw_altitude_m) "
        "VALUES ($1,$2,$3,$4,$5,$6,$7)",
        [
            UplinkId,
            maps:get(gateway_id, GW),
            maps:get(rssi, GW, undefined),
            maps:get(snr, GW, undefined),
            maps:get(gw_latitude, GW, undefined),
            maps:get(gw_longitude, GW, undefined),
            maps:get(gw_altitude_m, GW, undefined)
        ]).
