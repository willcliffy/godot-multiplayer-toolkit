# Dedicated & Listen Server Guide

This guide covers `GMTNetwork`, `GMTPlayerSpawner`, `GMTPlayerRoster`, `GMTConfig`, and `GMTConnectionPanel`.

## Core Components

### 1. `GMTNetwork`
A single node (can be placed in a persistent root scene or registered as an Autoload) that manages `SceneTree.multiplayer`:
- `start_host(port, transport)` — starts a **Listen Server** and emits `player_joined(1)` for the local host player.
- `start_dedicated_server(port, transport)` — starts a **Dedicated Server** (no local player `1`). Auto-runs in `_ready()` when `auto_start_dedicated_server` is true and `GMTConfig.is_dedicated_server()` is true.
- `start_client(address, port, transport)` — connects to a server. Accepts bare hosts (`127.0.0.1`), `host:port`, or full `ws://` / `wss://` URLs.
- `shutdown()` — cleanly closes the peer, disconnects `multiplayer` signals, and restores `OfflineMultiplayerPeer.new()`.

### 2. `GMTPlayerSpawner`
Extends `MultiplayerSpawner` to eliminate common boilerplate:
- Wire it in one line: `spawner.connect_to_network(network)` — automatically spawns on `player_joined`, despawns on `player_left`, and clears on `server_stopped`.
- Point `spawn_path` at a dedicated `Players` container node (leave `_spawnable_scenes` empty so `spawn_function` always runs).
- Assign `spawn_points` (`Marker3D` / `Node3D` / `Node2D` paths) to cycle spawn positions, or rely on the circular fallback.
- Choose `authority_mode`:
  - `CLIENT`: Each player owns their own `CharacterBody` (great for fast prototyping).
  - `SERVER`: Server owns the character; place a child `PlayerInput` node with `set_multiplayer_authority(peer_id)` if you want server-authoritative movement.

### 3. `GMTPlayerRoster`
Broadcasts each player's `display_name`, `color`, `ready`, and small `custom` dictionary over `@rpc("any_peer", "call_remote", "reliable")` and automatically cleans up entries when peers disconnect. Dedicated servers (detected via `GMTConfig.is_dedicated_server()`) are automatically skipped by `register_local_peer()`.

## CLI Flags & Environment Variables

Pass user flags **after `--`** when launching Godot from the command line:

| Flag | Env Var | Effect |
| --- | --- | --- |
| `--server` | — | Boots in dedicated server mode (`GMTConfig.is_dedicated_server()`). |
| `--port=<n>` | `GMT_PORT` / `PORT` | Overrides `default_port` (1–65535). |
| `--host=<addr>` | `GMT_HOST` | Overrides `default_host`. |
| `--transport=enet\|websocket` | `GMT_TRANSPORT` | Overrides `GMTNetwork.transport`. |
| `--local-server-override` | — | Forces `start_client()` to connect to `127.0.0.1:<port>` for quick local testing. |

Examples:
```bash
# Headless dedicated server on port 9001
godot --headless --path . -- --server --port=9001

# Native client overriding address to localhost
godot --path . -- --local-server-override --transport=enet
```

## Persistent Scene Pattern
If your game switches between levels (`Lobby` → `Arena`), make `GMTNetwork` and `GMTPlayerRoster` **Autoloads** (or keep them in a root `Main` node while swapping children inside a `World` node) so changing scenes does not trigger `_exit_tree()` and drop active connections.

## Running in Containers
To export and run the dedicated server and Web client locally via Docker or Podman instead of a bare VPS, see [Containers Guide](../containers/README.md) (`docker compose --profile dedicated up --build`).
