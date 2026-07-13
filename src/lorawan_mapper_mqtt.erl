%% Connects to the ChirpStack MQTT broker via emqtt, subscribes to the
%% configured uplink topic, and passes every received message to
%% lorawan_mapper_uplink:handle/2 in isolation (try/catch). Connection loss
%% is detected via trap_exit and reconnected with a fixed backoff.
-module(lorawan_mapper_mqtt).
-behaviour(gen_server).

-export([start_link/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(DEFAULT_RECONNECT_MS, 5000).

-record(state, {client :: pid() | undefined, config :: map(), reconnect_ms :: pos_integer()}).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

init([]) ->
    process_flag(trap_exit, true),
    {ok, Config} = application:get_env(lorawan_mapper, mqtt),
    ReconnectMs = maps:get(reconnect_interval_ms, Config, ?DEFAULT_RECONNECT_MS),
    self() ! connect,
    {ok, #state{client = undefined, config = Config, reconnect_ms = ReconnectMs}}.

handle_call(_Msg, _From, State) ->
    {reply, {error, unsupported}, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(connect, State = #state{config = Config, reconnect_ms = ReconnectMs}) ->
    case do_connect(Config) of
        {ok, Client} ->
            logger:info("lorawan_mapper_mqtt connected and subscribed"),
            {noreply, State#state{client = Client}};
        {error, Reason} ->
            logger:error("lorawan_mapper_mqtt connect failed: ~p, retrying in ~pms", [Reason, ReconnectMs]),
            erlang:send_after(ReconnectMs, self(), connect),
            {noreply, State#state{client = undefined}}
    end;
handle_info({publish, #{topic := Topic, payload := Payload}}, State) ->
    try
        lorawan_mapper_uplink:handle(Topic, Payload)
    catch
        Class:Reason:Stack ->
            logger:error("lorawan_mapper_mqtt: uplink handling crashed on ~s: ~p:~p~n~p",
                         [Topic, Class, Reason, Stack])
    end,
    {noreply, State};
handle_info({'EXIT', Client, Reason}, State = #state{client = Client, reconnect_ms = ReconnectMs}) ->
    logger:warning("lorawan_mapper_mqtt client exited: ~p, reconnecting in ~pms", [Reason, ReconnectMs]),
    erlang:send_after(ReconnectMs, self(), connect),
    {noreply, State#state{client = undefined}};
handle_info(_Msg, State) ->
    {noreply, State}.

%% internal

%% Wrapped defensively like lorawan_mapper_db:do_connect/1 - a connect
%% failure here must never crash this gen_server and bypass the reconnect
%% backoff below.
do_connect(Config) ->
    try
        do_connect_unsafe(Config)
    catch
        Class:Reason -> {error, {Class, Reason}}
    end.

do_connect_unsafe(Config) ->
    #{host := Host, port := Port, client_id := ClientId, topic := Topic} = Config,
    Opts0 = [
        {host, to_list(Host)},
        {port, Port},
        {clientid, ClientId},
        {clean_start, true},
        {keepalive, 60},
        {connect_timeout, 10}
    ],
    Opts1 = maybe_add_creds(Opts0, Config),
    Opts2 = maybe_add_ssl(Opts1, maps:get(ssl, Config, false), Config),
    case emqtt:start_link(Opts2) of
        {ok, Client} ->
            case emqtt:connect(Client) of
                {ok, _Props} ->
                    subscribe(Client, Topic, maps:get(qos, Config, 1));
                {error, _} = Error ->
                    Error
            end;
        {error, _} = Error ->
            Error
    end.

subscribe(Client, Topic, QoS) ->
    case emqtt:subscribe(Client, {Topic, QoS}) of
        {ok, _Props, _ReasonCodes} -> {ok, Client};
        {error, _} = Error ->
            emqtt:disconnect(Client),
            Error
    end.

maybe_add_creds(Opts, #{username := U, password := P}) when is_binary(U), U =/= <<>> ->
    Opts ++ [{username, U}, {password, P}];
maybe_add_creds(Opts, _Config) ->
    Opts.

maybe_add_ssl(Opts, true, Config) ->
    SslOptsMap = maps:get(ssl_opts, Config, #{}),
    SslOpts = [{K, V} || {K, V} <- maps:to_list(SslOptsMap), V =/= undefined],
    Opts ++ [{ssl, true}, {ssl_opts, SslOpts}];
maybe_add_ssl(Opts, false, _Config) ->
    Opts ++ [{ssl, false}].

to_list(H) when is_list(H) -> H;
to_list(H) when is_binary(H) -> binary_to_list(H).
