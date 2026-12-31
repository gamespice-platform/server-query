@tool
class_name GSA2SServer
extends GSSimA2sServer

## The A2S query protocol, so existing server trackers can see this server.
## For compatibility: trackers speak only A2S. Off by default ([member GSServerConfig.a2s_enabled]).
## Every request is challenged, [code]A2S_INFO[/code] included, against reflection. See [GSQueryChallenge].

const CHANNEL := "a2s"
const SERVICE := &"gs_a2s_server"

## Single-packet header: int32 -1.
const HEADER_SINGLE := 0xFFFFFFFF

## Multi-packet header: int32 -2.
const HEADER_MULTI := 0xFFFFFFFE

const REQUEST_INFO := 0x54          ## 'T'
const REQUEST_PLAYER := 0x55        ## 'U'
const REQUEST_RULES := 0x56         ## 'V'
const REQUEST_CHALLENGE := 0x57     ## 'W'
const REQUEST_PING := 0x69          ## 'i'

const RESPONSE_INFO := 0x49         ## 'I'
const RESPONSE_PLAYER := 0x44       ## 'D'
const RESPONSE_RULES := 0x45        ## 'E'
const RESPONSE_CHALLENGE := 0x41    ## 'A'
const RESPONSE_PING := 0x6A         ## 'j'

## The string an A2S_INFO request carries, null terminator included. Wire format, so spelled exactly.
const INFO_PAYLOAD := "Source Engine Query"

## Protocol version byte. 17 is what the protocol's servers report and what
## clients expect.
const PROTOCOL_VERSION := 17

## Extra Data Flag bits, listed in the order A2S serialises the fields they select.
## That order is not the numeric order of the bits; writing them numerically misparses silently.
const EDF_PORT := 0x80
const EDF_STEAM_ID := 0x10
const EDF_SPECTATOR := 0x40
const EDF_KEYWORDS := 0x20
const EDF_GAME_ID := 0x01

## Size a client expects a split response to be chunked at.
const SPLIT_SIZE := 1248
const SPLIT_HEADER_BYTES := 12
const SPLIT_PAYLOAD_BYTES := SPLIT_SIZE - SPLIT_HEADER_BYTES

## Ceiling on a split response, well under A2S's 255-packet limit, to bound reply size per small request.
const MAX_SPLIT_PACKETS := 16

## Longest string field written into a response.
const MAX_STRING_BYTES := 255

## Requests are tiny; anything larger is not one.
const MAX_REQUEST_BYTES := 512

## App ids that carry the protocol's one game-specific extra block.
## Gated on the id rather than a setting so a server that is not one of these cannot emit it.
const SHIP_APP_ID_FIRST := 2400
const SHIP_APP_ID_LAST := 2412

signal query_answered(address: String, request_type: int)

@export_group("Extra data (EDF)")

## 64-bit server identifier, sent as EDF [code]0x10[/code]. 0 omits the field.
## 0 unless an operator sets it: a made-up platform identity is a lie a client acts on.
@export var steam_id: int = 0

## Port of a spectator relay, sent with [member spectator_name] as EDF [code]0x40[/code]. 0 omits both.
@export var spectator_port: int = 0

## Name of the spectator relay. Sent only when [member spectator_port] is set.
@export var spectator_name: String = ""

## 64-bit game id, sent as EDF [code]0x01[/code]. 0 omits the field.
## Supersedes the 16-bit app id when that will not fit, so set [member GSServerConfig.a2s_app_id] truncated too.
@export var game_id: int = 0

@export_group("Game-specific extras")

## Game mode, for the app ids that carry the extra block. See [constant SHIP_APP_ID_FIRST].
@export_range(0, 255, 1) var extra_mode: int = 0

## Witness count, for the app ids that carry the extra block.
@export_range(0, 255, 1) var extra_witnesses: int = 0

## Duration, for the app ids that carry the extra block.
@export_range(0, 255, 1) var extra_duration: int = 0

var server: GSServer = null
var source: GSQuerySource = null

## Shared with [GSQueryServer] when they share a socket, so one secret covers both.
var challenge: GSQueryChallenge = null

var _udp: PacketPeerUDP = null
## True when the game transport owns the UDP port and hands A2S datagrams over.
var _shared: bool = false
var _limiter: GSQueryLimiter = null
var _next_split_id: int = 1
var _warned_player_trim := false

var _answered: int = 0
var _challenged: int = 0
var _refused: int = 0


func setup(p_server: GSServer, p_source: GSQuerySource) -> void:
	server = p_server
	source = p_source

	if challenge == null:
		challenge = GSQueryChallenge.new(server.config.query_challenge_ttl_sec)

	_limiter = GSQueryLimiter.new(
		server.config.query_rate_per_second, server.config.query_rate_burst
	)

	GSRegistry.register(SERVICE, self)


func _exit_tree() -> void:
	close()
	GSRegistry.unregister_instance(SERVICE, self)


## Binds this responder's own UDP socket.
## Not called when [GSQueryServer] listens on the same port; it owns the socket and hands datagrams over.
func open() -> GSResult:
	if not GSPlatform.can_listen():
		return GSResult.fail(
			GSError.CODE_UNSUPPORTED, "This platform cannot listen for connections."
		)

	var port := server.config.effective_a2s_port()

	# The game's UDP port may already belong to the transport (ENet behind a demux);
	# then A2S is a handler on it rather than a socket of its own.
	if server.has_method("share_udp_port") \
			and server.share_udp_port(port, looks_like_a2s, handle_datagram):
		_shared = true
		set_process(true)
		GSLog.info(CHANNEL, "A2S listening", {"port": port, "shared_with": "enet"})
		return GSResult.success(port)

	_udp = PacketPeerUDP.new()
	var err := _udp.bind(port, server.config.effective_query_bind_address())

	if err != OK:
		_udp = null
		return GSResult.failure(GSError.from_engine(
			err,
			"binding the A2S port %d" % port
		)).wrap(_bind_advice(port))

	set_process(true)
	GSLog.info(CHANNEL, "A2S listening", {"port": port})
	return GSResult.success(port)


## Explains the usual reason [method open] fails.
## A demuxing transport shares the game port so open never binds; failing here means a plain ENet
## transport or another process holds it. Use a different port, which most trackers will not find.
static func _bind_advice(port: int) -> String:
	return (
		"Could not open A2S on UDP %d. Something holds that port without sharing it "
		+ "(a UDP transport with no demux, such as plain ENet, or another process); "
		+ "set a2s_port to a free one — but note most trackers only look at the game port."
	) % port


func close() -> void:
	if _shared:
		if server != null and server.has_method("unshare_udp_port"):
			server.unshare_udp_port(handle_datagram)
		_shared = false
	if _udp != null:
		_udp.close()
		_udp = null


func is_listening() -> bool:
	return _udp != null or _shared


func describe() -> Dictionary:
	return {
		"listening": is_listening(),
		"answering": is_answering(),
		"port": server.config.effective_a2s_port() if server != null else 0,
		"answered": _answered,
		"challenged": _challenged,
		"refused": _refused,
		"limiter": _limiter.describe() if _limiter != null else {},
		"steam_id": steam_id,
		"spectator_port": spectator_port,
		"game_id": game_id,
	}


func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()

	if server == null:
		out.append("a2s not set up")
		return out

	out.append("port        %d/udp%s%s" % [
		server.config.effective_a2s_port(),
		"" if is_listening() else " (shared with the dot query listener)",
		"" if is_answering() else "  [sv_a2s 0: not answering]",
	])
	out.append("answered    %d" % _answered)
	out.append("challenged  %d" % _challenged)
	out.append("refused     %d (rate limited)" % _refused)
	out.append("app_id      %d%s" % [
		server.config.a2s_app_id,
		"  [extra block]" if _has_extra_block(server.config.a2s_app_id) else "",
	])

	var edf := PackedStringArray(["port"])
	if steam_id != 0:
		edf.append("server_id")
	if spectator_port > 0:
		edf.append("spectator:%d" % spectator_port)
	edf.append("keywords")
	if game_id != 0:
		edf.append("game_id")
	out.append("edf         %s" % ", ".join(Array(edf)))

	return out


## The version string A2S carries: the game's when one is running, the server's otherwise.
static func a2s_version(info: Dictionary) -> String:
	var game_version := str(info.get("game_version", ""))
	return game_version if game_version != "" else str(info.get("version", ""))
