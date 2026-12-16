# Choosing a Multiplayer Architecture

Pick the simplest topology that fits your game and playtest needs. You can always start with a **Listen Server** while prototyping and move to **Dedicated Server** or **P2P WebRTC** later.

| Dimension | Listen Server (`GMTNetwork.start_host`) | Dedicated Server (`GMTNetwork.start_dedicated_server`) | P2P Mesh (`GMTP2PSession`) |
| --- | --- | --- | --- |
| **Who hosts?** | One player's game instance (peer `1`) | Headless server process on a VPS/cloud box | All peers connect to each other via signaling + TURN |
| **Best player count** | 2–8 (co-op, LAN, quick tests) | 2–64+ (competitive, persistent worlds) | 2–6 (party/co-op without game server hosting) |
| **Hosting cost** | Free (direct IP / port forward) or LAN | VPS (~$4–$6/mo) running Godot headless | Small VPS for signaling + TURN relay (no game simulation on server) |
| **NAT traversal** | Host needs reachable port (or LAN/VPN) | Public server IP — clients connect outbound | Built-in ICE/STUN + `coturn` TURN fallback |
| **Web browser support** | Clients can be Web if host uses WebSocket + TLS proxy | Full Web + Native via Caddy `wss://` proxy | Full Web + Native (`webrtc-native` on desktop) |
| **Cheat resistance** | Host has authority | High (server runs simulation, never trusts clients) | Low–Medium (peers see/own their state; use deterministic host for shared state) |
| **Host migration** | Session ends if host quits | Server stays up even if all players leave | Deterministic lowest-peer-ID (`is_deterministic_host()`) adapts when peers leave |

## Transport Choice (for Client-Server)
- **WebSocket (`GMTNetwork.Transport.WEBSOCKET`)**: Works everywhere including **Web exports** and behind standard HTTPS/Caddy reverse proxies (`wss://`). Uses TCP under the hood.
- **ENet (`GMTNetwork.Transport.ENET`)**: Lower-latency UDP with unreliable sequenced channels for fast native-only action games. Not supported inside browser Web exports.
