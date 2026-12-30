<p align="right"><a href="../README.md">← Back to README</a></p>

# GameSpice Server Query docs

| File | What |
| --- | --- |
| [design.md](design.md) | why it is its own addon, the one hook in GameSpice Server, the boot handshake, sections and the revision, `info.signon`, the app slug, the GameSpice Stats bridge, what is not here |
| [exposure.md](exposure.md) | one socket or two, sharing ENet's port, the challenge, the bounded limiter, the snapshot cache, what A2S publishes |
| [a2s.md](a2s.md) | A2S field order, absent fields, the game-specific block, `folder`, what is not emitted |
| [history.md](history.md) | the bugs, and how each looked |

The wire spec, enough to write a client in any language, is [addons/gs_server_query/PROTOCOL.md](../addons/gs_server_query/PROTOCOL.md).
