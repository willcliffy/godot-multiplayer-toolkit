# Godot Multiplayer Toolkit

Clean, modular multiplayer primitives, working 3D demos, and a hosting-agnostic cloud deployment workflow for **Godot 4.4–4.7+**.

Whether you are prototyping a weekend co-op game, setting up a headless dedicated server, or connecting browser/desktop players peer-to-peer through a TURN relay, this repo gives you small, human- and agent-readable building blocks with zero heavy framework lock-in.

---

## What's Inside

| Path | Purpose |
| --- | --- |
| [`addons/GodotMultiplayerToolkit/`](addons/GodotMultiplayerToolkit/) | Modular Godot addon (`GMTNetwork`, `GMTP2PSession`, `GMTPlayerSpawner`, `GMTPlayerRoster`, `GMTConfig`, optional `GMTConnectionPanel`). Opt into only the nodes you need. |
| [`demos/`](demos/) | Launcher + two 3D demos: [Dedicated / Listen Server](demos/dedicated_server/) and [P2P WebRTC + TURN](demos/p2p_webrtc/). |
| [`signaling/`](signaling/) | Tiny Go WebSocket signaling server for WebRTC room codes and time-limited `coturn` TURN credentials. |
| [`deploy/`](deploy/) | Platform- and host-agnostic GDScript CLI (`deploy.gd`) + Ubuntu/Caddy/systemd/coturn bootstrap (`templates/setup.sh`). |
| [`containers/`](containers/) | Local multi-arch `Containerfile`s (`server`, `signaling`, `web`), `Caddyfile`, dev `coturn` config, and [`compose.yml`](compose.yml). |
| [`docs/`](docs/) | Practical guides for picking a topology, dedicated servers, and WebRTC P2P + TURN. |
| [`tests/`](tests/) | Automated headless Godot test suite (`tests/run_tests.gd`). |

---

## Where Do I Start?

### "I want a multiplayer game, but I don't know where to start."
Start with a **Listen Server ("Host + Play")** using [`demos/dedicated_server/`](demos/dedicated_server/dedicated_demo.tscn):
1. Open the project in Godot 4.4+ (tested on 4.7.2) and enable **Debug → Customize Run Instances… → Enable Multiple Instances (2)**.
2. Run the project, choose **Dedicated / Listen Server Demo**, click **Host** in window 1, and click **Join** in window 2.
3. No separate server binary or cloud setup is needed while iterating locally. Later, the exact same `GMTNetwork` + `GMTPlayerSpawner` scene can be exported as a headless **Dedicated Server** or switched to **P2P**.

Read [Choosing an Architecture](docs/choosing-an-architecture.md) for a quick breakdown of tradeoffs.

---

### "I want to create a P2P game, what do I do?"
Use `GMTP2PSession` + `GMTPlayerRoster` (see [`demos/p2p_webrtc/`](demos/p2p_webrtc/p2p_demo.tscn) and [P2P WebRTC & TURN Guide](docs/p2p-webrtc-and-turn.md)):
1. **Start the local signaling server** (requires Go 1.23+):
   ```bash
   cd signaling
   go run .
   ```
2. **If testing on Desktop (Windows/Linux/macOS)**, install Godot's official [`webrtc-native`](https://github.com/godotengine/webrtc-native/releases) GDExtension into `addons/webrtc_native/` (Web exports use the browser's built-in WebRTC automatically).
3. Run two instances, choose **P2P WebRTC + TURN Demo**, click **Create Room** in one, copy the 8-character room code, and **Join Room** in the other.
4. When you're ready to playtest across different home routers/NATs, deploy to any Ubuntu VPS with `--mode=p2p` (see [Deploy Guide](deploy/README.md)) to automatically configure Caddy + signaling + `coturn` TURN relay.

---

### "I want to create a game that requires a dedicated server, how do I get started?"
Use `GMTNetwork` + `GMTPlayerSpawner` + `GMTPlayerRoster` (see [`demos/dedicated_server/`](demos/dedicated_server/dedicated_demo.tscn) and [Dedicated Server Guide](docs/dedicated-server.md)):
1. **Run a local dedicated server** from the terminal:
   ```bash
   godot --headless --path . -- --server --port=9001
   ```
2. **Run a client** (either from the editor or via CLI with `-- --local-server-override`):
   ```bash
   godot --path . -- --local-server-override
   ```
3. Customize `demos/shared/character.tscn` or swap `GMTPlayerSpawner.authority_mode` to `SERVER` if you want server-authoritative gameplay.
4. When ready to test online with friends, follow the [Deploy Guide](deploy/README.md) (inspired by [Deploy Your Game Server to the Cloud in an Afternoon](https://blog.rushdownstudio.com/deploy-your-game-server-to-the-cloud-in-an-afternoon/)) to ship your Web export + Linux server to any Ubuntu VPS in one command.

---

## Using the Addon in Your Own Project

1. Copy `addons/GodotMultiplayerToolkit/` into your project's `addons/` folder.
2. Enable **Godot Multiplayer Toolkit** in **Project → Project Settings → Plugins**.
3. Add only the components you want to your scene (or make `GMTNetwork` / `GMTPlayerRoster` an Autoload if you change scenes during gameplay):
   - **`GMTNetwork`**: Unified Client / Listen Server / Dedicated Server manager (`ENet` or `WebSocket`).
   - **`GMTPlayerSpawner`**: `MultiplayerSpawner` with `spawn_player` / `despawn_player`, spawn-point cycling, and pre-tree authority assignment.
   - **`GMTPlayerRoster`**: Synced peer display names, colors, and ready states (works in both client-server and P2P).
   - **`GMTP2PSession`**: WebRTC mesh + room-code signaling + STUN/TURN setup wired into `WebRTCMultiplayerPeer`.
   - **`GMTConfig`**: Static CLI/env helpers (`--server`, `--port=`, `--host=`, `--transport=`, `--local-server-override`).
   - **`GMTConnectionPanel`**: Optional drop-in UI prefab for Host / Join / Disconnect.

---

## Running Tests

```bash
# Go signaling + TURN unit & WebSocket tests
cd signaling && go test -v ./...

# Godot headless unit & loopback integration tests
godot --headless --path . --script res://tests/run_tests.gd
```
