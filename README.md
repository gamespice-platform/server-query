[![Server Query - GameSpice addon](https://raw.githubusercontent.com/gamespice-platform/server-query/main/docs/banner.png)](https://moddingcommunity.com/a/57-gs-server-query)

Lets a game server answer "who is on you, what are you running, and is it worth joining". It speaks two protocols from one snapshot, so they never disagree about the player count.

Requires Godot 4.7+.

This is a GameSpice addon, MIT licensed and built with Claude Code. `examples/query_selftest.tscn` runs headless and exercises both protocols. The query port is live on the servers of the games in [Zee's Games](https://zeesgames.com), which are all built on GameSpice addons. Bug reports go to the [issue tracker](https://github.com/gamespice-platform/server-query/issues).

| | **DQP** (the GS query protocol) | **A2S** |
| --- | --- | --- |
| Default | on | off |
| Transport | UDP, and WebSocket when enabled | UDP only |
| Body | JSON | packed bytes |
| Extensible | add a field | breaks parsers |
| Game state | a whole section | substrings in `keywords` |
| Conditional polling | yes (`if_rev`) | no |
| Reachable from a browser | yes | no |
| Existing tooling | none | twenty years of it |

Server-list sites, chat bots and uptime monitors speak A2S, so all of A2S is implemented, every request and every extra-data field.

## What it does

| Feature | State |
| --- | --- |
| DQP, the GS query protocol: JSON over UDP and WebSocket | Works, on by default |
| A2S compatibility for existing server browsers and tooling | Works, off by default |
| One snapshot behind both protocols, so counts never disagree | Works |
| Challenge on every query | Works |
| `info`, `players` and other sections, with `query_player_detail` | Works |
| Conditional polling (`if_rev`) | Works (DQP only) |
| Queries from a browser | Works (DQP only) |
| Your game's own state as a section | Works |

## Install / Getting started

1. Get [Godot 4.7+](https://godotengine.org/download).
2. Either use [GameSpice Bootstrap](https://github.com/gamespice-platform/bootstrap), which clones every project and links the addons, or copy `addons/gs_server_query/`, [GameSpice Core](https://github.com/gamespice-platform/core)'s `addons/gs_core/` and [GameSpice Server](https://github.com/gamespice-platform/server)'s `addons/gs_server/` into your project and enable gs-server-query in *Project > Project Settings > Plugins*.

[GameSpice Stats](https://github.com/gamespice-platform/stats) is optional.

```bash
git clone https://github.com/gamespice-platform/server-query
cp -r server-query/addons/gs_server_query your-project/addons/   # then enable the plugin; copy gs_core too
```

## Use

```gdscript
var host := GSQueryHost.new()
host.app_url = "your-app-url"   # the app's URL segment on the website
server.add_child(host)          # finds the server and plugs itself in
```

A server with no host attached answers nothing on the query port.

## One socket, or two

The protocols are told apart by their first four bytes (`FF FF FF FF` is A2S, `DQP1` is DQP), so both can answer on one UDP port. The game port is the only port a tracker will try.

```gdscript
config.query_enabled = true
config.a2s_enabled = true
config.query_port = 0      # 0 = the A2S port, so one socket serves both
config.a2s_port = 0        # 0 = the game port
```

Different ports bind separately. On the game port with GameSpice Server's default transport (`GSTransportDual`) both protocols share the transport's UDP socket and nothing binds a second one. If another process or a plain ENet transport holds the port, the bind fails and the log says so. Then set `query_port` to a free port, though most trackers will not look there.

## Every query is challenged

UDP source addresses are easy to forge, and a query is a small request with a large reply, which is how amplification attacks work. An unchallenged request gets a cookie smaller than the request. The cookie is an HMAC of the address, port and time, so a forger never receives one. The server stores nothing per request, only one 32-byte secret.

## What a query can ask for

| Section | Content |
| --- | --- |
| `info` | Identity, counts, addresses. `info.connecting` shows players still joining. |
| `players` | One row per player, governed by `query_player_detail`. |
| `rules` | Server variables a querier may see. |
| `game` | Whatever the game contributes through a `GSQueryProvider`. |
| `teams` | Sides and their sizes. |
| `rotation` | What is playing, what is next, what else this server runs. |
| `perf` | Tick, frame time, memory, uptime. |
| `build` | Engine, server and platform versions. |
| `stats` | Declared statistics, their schema and server-wide totals. |
| `player_stats` | Per-player statistics. Off unless an operator configures it. |

Every response carries a revision that changes only when something meaningful did. Send the one you hold and get a few bytes back when nothing moved:

```json
{"sections": ["info", "players"], "if_rev": 41}
```

## From a browser

With `query_websocket` on, the same protocol is served as JSON text frames:

```js
const ws = new WebSocket("ws://example.com:27018");
ws.onopen = () => ws.send(JSON.stringify({ sections: ["info", "players"] }));
ws.onmessage = e => console.log(JSON.parse(e.data));
```

## Adding your game's state

```gdscript
class FcQuery extends GSQueryProvider:
    func _provider_name() -> String:
        return "fc"

    func _contribute(snapshot: GSQuerySnapshot) -> void:
        snapshot.info["bots"] = match_state.bot_count()
        snapshot.contribute_game({
            "phase": match_state.phase_name(),
            "round": match_state.round_number,
            "time_left": match_state.seconds_remaining(),
        })

GSRegistry.get_service(&"gs_query_source").add_provider(FcQuery.new())
```

Only a provider can report the bot count, because the server never sees a bot connect. The map shown in `info.map` is GameSpice Server's `GSGameManager.reported_map()`: the map the game reported with `set_current_map`, or the game's display name. Reporting a map drops the cached snapshot.

## Statistics

`GSQueryStats` bridges GameSpice Stats without depending on it.

| Kind | Default |
| --- | --- |
| What this server has done since it booted | On, identifies nobody. |
| Published stats totalled across everyone | On, identifies nobody. |
| One row per player | Off. Also needs `player_key_format` (or a resolver). Rows carry the display name and userid only, never the stats key. |

## Protocol

[addons/gs_server_query/PROTOCOL.md](addons/gs_server_query/PROTOCOL.md) is enough to write a client in any language and ends with one in about thirty lines of Python. [GameSpice Browser](https://github.com/gamespice-platform/browser) is the client for a Godot project.

## Testing

Import the project once, then run `examples/query_selftest.tscn` headless with Godot. It runs both protocols without a socket and also binds the listeners for real.

## Documentation

- [`docs/a2s.md`](docs/a2s.md): A2S.
- [`docs/design.md`](docs/design.md): Design.
- [`docs/exposure.md`](docs/exposure.md): Exposure.
- [`docs/history.md`](docs/history.md): History.

## Used by

### Zee's Games

Zee's Games is a collection of games I made on GameSpice, for demonstration and for fun. They show what the platform can do, and they run on live servers you can join. Anybody can create games on GameSpice, and each addon is its own repository and can be used separately from the games and from the rest of GameSpice.

These games vendor this addon:

- [Fatal Contact](https://zeesgames.com/fatal-contact)
- [Airdrift](https://zeesgames.com/airdrift)
- [Playlot](https://zeesgames.com/playlot)
- [Hungario](https://zeesgames.com/hungario)
- [Buses From Hell](https://zeesgames.com/buses-from-hell)
- [Smash Copter](https://zeesgames.com/smash-copter)
- [Zombie Zone](https://zeesgames.com/zombie-zone)
- [Hide n Seek](https://zeesgames.com/hide-n-seek)
- [Prop Hunt](https://zeesgames.com/prop-hunt)
- [Murder Mystery](https://zeesgames.com/murder-mystery)
- [Deathrun](https://zeesgames.com/deathrun)
- [Dangerous Delivery](https://zeesgames.com/dangerous-delivery)
- [Look At Me](https://zeesgames.com/look-at-me)

The whole collection is at [zeesgames.com](https://zeesgames.com).

## Status

GameSpice is still a big work in progress and in active development. A lot of it works, but it is not ready yet.

GameSpice and the games built on it are now over 1.5 million lines of code as a whole. There is a lot to it, and that is a big part of why things take time. It is developed by one person right now, [gamemann](https://github.com/gamemann).

Expect rough edges and breaking changes. No dates are promised. Report problems on the [issue tracker](https://github.com/gamespice-platform/server-query/issues).

## Licence

MIT licence, see [LICENSE](LICENSE). The only closed part of the [**GameSpice**](https://gamespice.net) platform is the web back end; you can use your own instead of GameSpice's.
