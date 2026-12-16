# P2P WebRTC & TURN Guide

This guide covers `GMTP2PSession`, the Go `signaling/` service, and `coturn` NAT traversal.

## How It Works
1. Players connect over WebSocket to `signaling/` (`/signal`) to **create** or **join** an 8-character room code (`A–Z`, `2–7`).
2. When `-turn-url` is configured on the signaling server, each admitted client receives fresh, time-limited `coturn` HMAC-SHA1 credentials (valid 4 hours).
3. `GMTP2PSession` creates a `WebRTCMultiplayerPeer` mesh and exchanges SDP offers/answers and ICE candidates through the signaling server.
4. Once peers connect, `multiplayer.multiplayer_peer` is live — `@rpc`, `MultiplayerSynchronizer`, and `GMTPlayerRoster` work just like client-server Godot multiplayer.
   - If you need a single peer to arbitrate shared world state, use `session.is_deterministic_host()` (lowest ready peer ID).

## Testing Locally (No Cloud Needed)

1. **Start the signaling server**:
   ```bash
   cd signaling
   go run .
   ```
   This listens on `ws://127.0.0.1:8080/signal` with open rooms (no invite token needed locally).

2. **Install `webrtc-native` (Desktop only)**:
   Browser **Web** exports use WebRTC built into the browser, so no extension is needed on Web.
   For **Windows / Linux / macOS** desktop builds, install the official [godotengine/webrtc-native](https://github.com/godotengine/webrtc-native/releases) GDExtension into `addons/webrtc_native/` (ignored by git).

   Example for Windows x64 (PowerShell from repo root):
   ```powershell
   $archive = Join-Path $env:TEMP 'webrtc-native-1.2.2.zip'
   $release = 'https://github.com/godotengine/webrtc-native/releases/download/1.2.2-stable/godot-extension-webrtc_native.zip'
   curl.exe --fail --location $release --output $archive
   $files = tar -tf $archive | Where-Object {
       $_ -match '^addons/webrtc_native/(LICENSE\.[^/]+|webrtc_native\.gdextension|lib/[^/]+\.windows\.[^/]+\.x86_64\.dll)$'
   }
   tar -xf $archive $files
   ```
   Then run `godot --headless --path . --editor --import` once so Godot registers the extension.

3. **Run two game instances** (e.g., via Godot Editor's *Customize Run Instances*), open **P2P WebRTC + TURN Demo**, click **Create Room** in one, and join with the 8-character code in the other.

## Environment Variables for Native Builds
| Variable | Purpose |
| --- | --- |
| `GMT_SIGNAL_URL` | Signaling URL (e.g. `wss://game.example.com/signal`) |
| `GMT_INVITE_TOKEN` | Invite token when connecting to an invite-gated signaling server |
| `GMT_TURN_URL` / `GMT_TURN_USERNAME` / `GMT_TURN_PASSWORD` | Optional standalone TURN credentials when testing without signaling-issued TURN |

## Web Export Behavior
When exported to **Web**:
- `GMTP2PSession` automatically connects to `wss://<page-host>/signal` (or `ws://` on HTTP).
- Opening `https://your-domain.com/#invite=<token>` automatically forwards `<token>` as the signaling invite.
- See [Deploy Guide](../deploy/README.md) to deploy the Web export + signaling + `coturn` to any Ubuntu server, or [Containers Guide](../containers/README.md) (`docker compose --profile p2p-turn up --build`) to test signaling + `coturn` locally in containers.
