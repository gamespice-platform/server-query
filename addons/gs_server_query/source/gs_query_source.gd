@tool
class_name GSQuerySource
extends GSSimQuerySource

## Builds the snapshot both query protocols answer from, and caches it.
## The cache is a security control: rebuilding at most once per [member GSServerConfig.query_cache_sec]
## stops small packets from making the server walk every session and cvar per query.

const CHANNEL := "query"
const SERVICE := &"gs_query_source"

## Player detail policies, in decreasing order of what they reveal.
const DETAIL_FULL := "full"
const DETAIL_NAMES := "names"
const DETAIL_COUNT := "count"
const DETAIL_NONE := "none"

signal snapshot_rebuilt(snapshot: GSQuerySnapshot)

var server: GSServer = null

## The GameSpice Stats bridge, when one is attached. Optional; see [GSQueryStats].
var stats: GSQueryStats = null

## The app's URL segment on the website, which is this game's code name.
## Display only and forgeable: nothing may treat it as proof of which app a server belongs to.
## Set through [member GSQueryHost.app_url]. Falls back to the running game's id.
var app_url: String = ""

## Registered providers, in registration order.
var _providers: Array[Object] = []

var _snapshot_type: Script = GSQuerySnapshot
var _snapshot: GSQuerySnapshot = null
var _built_ms: int = 0
var _rev: int = 0
var _last_etag: String = ""


func setup(p_server: GSServer) -> void:
	server = p_server
	GSRegistry.register(SERVICE, self)


func _exit_tree() -> void:
	GSRegistry.unregister_instance(SERVICE, self)


## Registers a provider. Validated now so a mistake is a startup error.
func add_provider(provider: Object) -> GSResult:
	var valid := GSQueryProvider.validate(provider)
	if not valid.ok:
		GSLog.error(
			CHANNEL, "refused a query provider", {"detail": valid.error.message}
		)
		return valid

	if _providers.has(provider):
		return GSResult.fail(
			GSError.CODE_STATE,
			"That query provider is already registered.",
			GSQueryProvider.name_of(provider)
		)

	_providers.append(provider)
	invalidate()

	GSLog.debug(
		CHANNEL,
		"query provider added",
		{"provider": GSQueryProvider.name_of(provider)}
	)

	return GSResult.success(provider)


func remove_provider(provider: Object) -> void:
	if not _providers.has(provider):
		return
	_providers.erase(provider)
	invalidate()


func provider_names() -> PackedStringArray:
	var out := PackedStringArray()
	for provider in _providers:
		out.append(GSQueryProvider.name_of(provider))
	return out


## The current snapshot, rebuilding it if the cache has expired.
## Drops the cache, so the next query rebuilds.
## Drops the snapshot rather than zeroing the build time, which would stay "fresh" early in the process.
func invalidate() -> void:
	_snapshot = null


func revision() -> int:
	return _rev


func _build_info() -> Dictionary:
	var config := _config()
	var console := server.console if server != null else null

	var sessions: Array[GSClientSession] = []
	var playing := 0
	if server != null:
		sessions = server.sessions()
		playing = server.player_count()

	var transport_name := ""
	var web_clients := false
	if server != null:
		var described := server.describe()
		transport_name = str(described.get("transport", ""))
		web_clients = bool(described.get("web_clients", false))

	var info := {
		"protocol": GSQueryProtocol.VERSION,
		"name": config.hostname,
		"server_id": config.server_id,
		"version": GSServer.VERSION,
		# The RPC surface, so a browser can tell whether it can join. In `info` because listings already fetch it.
		"signon": GSSignon.revision([GSServer, GSChatManager]),
		# The game's own map when it reported one, and the game's name when it did not
		# (see GSGameManager.reported_map). It was the content id unconditionally,
		# which every A2S listing then printed as `owner/repo` in its map column.
		"map": server.games.reported_map() if _has_games() else "",
		"game_id": server.games.current().game_id if _has_current_game() else "",
		"game": _game_description(),
		# The app slug; also A2S's `folder`, and the two must agree or one server appears twice in a list.
		"app": effective_app_url(),
		"folder": _folder(),
		"players": playing,
		# Overridden by any provider that knows better. Nothing in GameSpice Server can:
		# a bot is a game concept and the server never sees one connect.
		"bots": 0,
		# The count A2S has no field for, and the one that tells an operator their
		# server is unreachable rather than empty: clients that are connecting but
		# have not spawned.
		"connecting": sessions.size() - playing,
		"max_players": config.max_players,
		"reserved_slots": config.reserved_slots,
		"visibility": "password" if config.password != "" else "public",
		"server_type": "dedicated" if GSPlatform.is_headless() else "listen",
		"os": _os_name(),
		"tags": Array(config.tags),
		"port": config.port,
		"tickrate": config.tickrate,
		"uptime": server.uptime_seconds() if server != null else 0,
		"state": server.state_name().to_lower() if server != null else "stopped",
		"transport": transport_name,
		"web_clients": web_clients,
		"secure": false,
	}

	_add_optional_info(info, config)
	_apply_console_info(info, config, console)

	return info


## Fields that exist only when the server serves ENet over UDP, the query listener, or a game.
func _add_optional_info(info: Dictionary, config: GSServerConfig) -> void:
	# Where a native client can reach ENet over UDP, when this server serves it.
	# A native build that reads this tries UDP first and falls back to WebSocket;
	# absent (or 0) it goes straight to WebSocket, as every client did before.
	var enet_udp := 0
	if server != null and server.has_method("enet_port"):
		enet_udp = int(server.call("enet_port"))
	if enet_udp > 0:
		info["enet_port"] = enet_udp

	# Advertised so a tracker that found this server through A2S on the game port
	# can discover the richer protocol without being told where it is.
	if config.query_enabled:
		info["query"] = {
			"protocol": GSQueryProtocol.MAGIC,
			"version": GSQueryProtocol.VERSION,
			"port": config.effective_query_port(),
			"websocket_port": config.effective_query_websocket_port() \
				if config.query_websocket else 0,
		}

	if _has_current_game():
		var descriptor := server.games.current()
		info["game_version"] = descriptor.version
		info["content"] = descriptor.manifest_url != ""


## Live console values override the boot-time config in the listing.
func _apply_console_info(info: Dictionary, config: GSServerConfig, console: Variant) -> void:
	if console != null:
		# Read through the console rather than the config: an operator who typed
		# `hostname "Something Else"` expects the listing to say so, and the config
		# is only the boot-time value.
		info["name"] = console.get_string("hostname", config.hostname)
		info["max_players"] = console.get_int("sv_maxplayers", config.max_players)
		info["visibility"] = "password" \
			if console.get_string("sv_password", "") != "" else "public"


## Sides and their sizes, read from a team roster if the project has one.
## Duck-typed: naming a missing class_name would fail to parse and stop the server answering queries.
## A provider may replace this by writing [code]teams[/code] into the game section.
func _build_teams() -> Dictionary:
	var roster := GSRegistry.get_service(&"gs_team_roster")
	if roster == null or not is_instance_valid(roster):
		return {}
	if not roster.has_method("counts"):
		return {}

	var counts: Dictionary = roster.call("counts")
	var out := {}

	for team_id in counts:
		out[str(team_id)] = {"players": int(counts[team_id])}

	if roster.has_method("is_balanced"):
		out["_balanced"] = bool(roster.call("is_balanced"))

	return out


## What is playing, what is queued, and what else this server can run.
func _build_rotation() -> Dictionary:
	if not _has_games():
		return {}

	var games := server.games
	var out := {
		"current": games.current().game_id if _has_current_game() else "",
		"games": Array(games.game_ids()),
	}

	var pending: GSGameDescriptor = games.pending()
	if pending != null:
		out["next"] = pending.game_id
		# Present only while a change is in flight, so a querier can tell
		# "changing to X now" from "X is somewhere in the rotation".
		out["changing"] = true

	return out


## Server health, for an operator and a monitor rather than for a player.
## Excluded from the revision hash; see [constant GSQuerySnapshot.VOLATILE_SECTIONS].
func _build_perf() -> Dictionary:
	var out := {
		"fps": int(Engine.get_frames_per_second()),
		"tickrate": _config().tickrate,
		"uptime": server.uptime_seconds() if server != null else 0,
	}

	# Performance monitors are the engine's own numbers and are cheap to read, but
	# a headless build reports some of them as zero rather than omitting them, so
	# a zero here means "not measured" and not "instant".
	var frame_ms := Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	if frame_ms > 0.0:
		out["frame_ms"] = snappedf(frame_ms, 0.01)

	var mem := Performance.get_monitor(Performance.MEMORY_STATIC)
	if mem > 0.0:
		out["memory_mb"] = snappedf(mem / 1048576.0, 0.1)

	if server != null:
		out["sessions"] = server.sessions().size()

	return out


## Engine, server and platform versions. Static for the life of the process.
func _build_build() -> Dictionary:
	var engine := Engine.get_version_info()

	return {
		"engine": "Godot %s" % str(engine.get("string", "")),
		"engine_major": int(engine.get("major", 0)),
		"engine_minor": int(engine.get("minor", 0)),
		"server": GSServer.VERSION,
		"query": GSQueryProtocol.VERSION,
		"os": _os_name(),
		"arch": Engine.get_architecture_name(),
		"debug": OS.is_debug_build(),
		"headless": GSPlatform.is_headless(),
	}


## The player policy in force, preferring the live cvar over the boot config.
func player_detail() -> String:
	if server != null and server.console != null:
		return server.console.get_string(
			"sv_query_players", _config().query_player_detail
		)
	return _config().query_player_detail


func _config() -> GSServerConfig:
	if server != null and server.config != null:
		return server.config
	return GSServerConfig.new()


func _has_games() -> bool:
	return server != null and server.games != null


func _has_current_game() -> bool:
	return _has_games() and server.games.current() != null


## The app slug this server reports, falling back through what it knows.
## The app slug this server reports: console, then config, then the running game's id.
func effective_app_url() -> String:
	if server != null and server.console != null:
		var live := server.console.get_string("sv_query_app", "")
		if live != "":
			return GSPaths.slugify(live)

	if app_url != "":
		return GSPaths.slugify(app_url)

	if _has_current_game():
		return server.games.current().game_id

	return ""


## A2S's short folder name: the app slug, or whatever the operator pinned.
## The default "dot" is the same on every server here, so it is useless as a grouping key.
func _folder() -> String:
	var configured := _config().a2s_game_folder
	if configured != "" and configured != "dot":
		return configured

	var app := effective_app_url()
	return app if app != "" else configured


func _game_description() -> String:
	var config := _config()
	if config.a2s_game_description != "":
		return config.a2s_game_description
	if _has_current_game():
		var descriptor := server.games.current()
		if descriptor.display_name != "":
			return descriptor.display_name
	return config.a2s_game_folder


static func _os_name() -> String:
	var name := OS.get_name().to_lower()
	if name.contains("windows"):
		return "windows"
	if name.contains("macos") or name.contains("ios"):
		return "macos"
	if name.contains("android"):
		return "android"
	if name.contains("web"):
		return "web"
	return "linux"


func describe() -> Dictionary:
	var snap := snapshot()
	return {
		"rev": snap.rev,
		"providers": Array(provider_names()),
		"cache_sec": _config().query_cache_sec,
		"player_detail": player_detail(),
		"rules": snap.rules.size(),
	}


func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()
	out.append("providers   %s" % (
		", ".join(Array(provider_names())) if not _providers.is_empty() else "none"
	))
	out.append("cache       %.1fs" % _config().query_cache_sec)
	out.append("players     %s" % player_detail())
	out.append("")
	out.append_array(snapshot().describe_lines())
	return out
