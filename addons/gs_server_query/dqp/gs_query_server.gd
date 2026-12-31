@tool
class_name GSQueryServer
extends GSSimQueryServer

## The dot query protocol: sections asked for à la carte. See [GSQueryProtocol] for the wire format.
## Every UDP query is challenged with an address-bound cookie first; revisions make polling nearly free.
## With [member GSServerConfig.query_websocket] on, a browser can use it as JSON. Registered as [code]gs_query_server[/code].

const CHANNEL := "query"
const SERVICE := &"gs_query_server"

## Most a single querier may ask for in one request: every section plus a few spare, to stop one named hundreds of times.
const MAX_SECTIONS := 16

## Simultaneous WebSocket queriers; a query connection is short-lived, so this stops file-descriptor hoarding.
const MAX_WEBSOCKET_CLIENTS := 32

## Seconds a WebSocket querier may sit idle before it is dropped.
const WEBSOCKET_IDLE_MS := 30_000

## Largest text frame accepted from a WebSocket querier.
const MAX_WEBSOCKET_REQUEST_BYTES := 4096

signal query_answered(address: String, sections: PackedStringArray)

var server: GSServer = null
var source: GSQuerySource = null
var challenge: GSQueryChallenge = null

var _udp: PacketPeerUDP = null
## True when the game transport owns the UDP port and hands query datagrams over.
var _shared: bool = false
var _tcp: TCPServer = null
var _ws_clients: Array[Dictionary] = []

## The A2S responder sharing this socket, when both are on the same port.
var _a2s: GSA2SServer = null

var _limiter: GSQueryLimiter = null
var _next_response_id: int = 1

var _answered: int = 0
var _unchanged: int = 0
var _challenged: int = 0
var _refused: int = 0


func setup(p_server: GSServer, p_source: GSQuerySource) -> void:
	server = p_server
	source = p_source
	challenge = GSQueryChallenge.new(server.config.query_challenge_ttl_sec)

	_limiter = GSQueryLimiter.new(
		server.config.query_rate_per_second, server.config.query_rate_burst
	)

	GSRegistry.register(SERVICE, self)


func _exit_tree() -> void:
	close()
	GSRegistry.unregister_instance(SERVICE, self)


func open() -> GSResult:
	if not GSPlatform.can_listen():
		return GSResult.fail(
			GSError.CODE_UNSUPPORTED, "This platform cannot listen for connections."
		)

	var config := server.config
	var port := config.effective_query_port()

	# The game's UDP port may already belong to the transport (ENet behind a demux):
	# then this is a handler on that socket, A2S included once it is attached.
	if server.has_method("share_udp_port") \
			and server.share_udp_port(port, _claims, handle_datagram):
		_shared = true
		GSLog.info(CHANNEL, "query listening", {"port": port, "shared_with": "enet"})
		if config.query_websocket:
			_open_websocket()
		set_process(true)
		return GSResult.success(port)

	_udp = PacketPeerUDP.new()
	var err := _udp.bind(port, config.effective_query_bind_address())

	if err != OK:
		_udp = null
		return GSResult.failure(GSError.from_engine(
			err, "binding the query port %d" % port
		)).wrap(
			# A demuxing transport shared the port above, so this is one that does
			# not (plain ENet) or another process.
			"Could not open the dot query listener on UDP %d. Something holds that "
			% port + "port without sharing it (a UDP transport with no demux, such as "
			+ "plain ENet, or another process); set query_port to a free one."
		)

	GSLog.info(CHANNEL, "query listening", {"port": port})

	if config.query_websocket:
		_open_websocket()

	set_process(true)
	return GSResult.success(port)


func _open_websocket() -> void:
	var port := server.config.effective_query_websocket_port()

	_tcp = TCPServer.new()
	var err := _tcp.listen(port, server.config.effective_query_bind_address())

	if err != OK:
		_tcp = null
		GSLog.warn(
			CHANNEL,
			"could not open the query WebSocket port",
			{"port": port, "detail": error_string(err)}
		)
		return

	GSLog.info(CHANNEL, "query WebSocket listening", {"port": port})


## Hands A2S datagrams arriving on this socket to the A2S responder.
## The protocols are told apart by their first four bytes, so one game port serves both.
func attach_a2s(a2s: GSA2SServer) -> void:
	_a2s = a2s
	# One secret for both, so an operator reading `query_status` sees one challenge
	# window rather than two that expire at different times.
	a2s.challenge = challenge
	GSLog.info(
		CHANNEL,
		"A2S sharing the query socket",
		{"port": server.config.effective_query_port()}
	)


func close() -> void:
	for client in _ws_clients:
		_close_ws_client(client)
	_ws_clients.clear()

	if _shared:
		if server != null and server.has_method("unshare_udp_port"):
			server.unshare_udp_port(handle_datagram)
		_shared = false
	if _udp != null:
		_udp.close()
		_udp = null
	if _tcp != null:
		_tcp.stop()
		_tcp = null


func is_listening() -> bool:
	return _udp != null or _shared


func describe() -> Dictionary:
	return {
		"listening": is_listening(),
		"answering": is_answering(),
		"port": server.config.effective_query_port() if server != null else 0,
		"websocket": _tcp != null,
		"answered": _answered,
		"unchanged": _unchanged,
		"challenged": _challenged,
		"refused": _refused,
		"limiter": _limiter.describe() if _limiter != null else {},
		"a2s_shared": _a2s != null,
	}


func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()

	if server == null:
		out.append("query not set up")
		return out

	out.append("port        %d/udp%s%s" % [
		server.config.effective_query_port(),
		" (+ a2s)" if _a2s != null else "",
		"" if is_answering() else "  [sv_query 0: not answering]",
	])
	if _tcp != null:
		out.append("websocket   %d/tcp (%d connected)" % [
			server.config.effective_query_websocket_port(), _ws_clients.size()
		])
	out.append("answered    %d (%d unchanged)" % [_answered, _unchanged])
	out.append("challenged  %d" % _challenged)
	out.append("refused     %d (rate limited or oversized)" % _refused)
	if challenge != null:
		out.append("challenge   %.0fs window" % (challenge.ttl_sec * 2.0))
	return out
