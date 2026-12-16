# WebRTC Signaling & TURN Credential Service

A minimal, single-binary Go WebSocket signaling server for Godot's `GMTP2PSession` (`WebRTCMultiplayerPeer`). It manages 8-character room codes, relays WebRTC SDP offers/answers and ICE candidates, and optionally issues time-limited `coturn` HMAC-SHA1 TURN credentials.

## Quick Local Run

```bash
cd signaling
go run .
```

By default it listens on `127.0.0.1:8080` and exposes `/signal`.

### Flags

| Flag | Default | Description |
| --- | --- | --- |
| `-listen` | `127.0.0.1:8080` | HTTP listen address |
| `-turn-url` | `""` | Public TURN URL (e.g. `turn:game.example.com:3478`). Enables TURN credential issuance when set. |
| `-max-peers` | `6` | Maximum peers allowed in a room (`2`–`32`) |
| `-require-invite` | `true` | Require an `invite` token on `create`/`join` when `-turn-url` is enabled |

When `-turn-url` is set, the server reads `turn-secret` (and `invite-token` if `-require-invite=true`) from `$CREDENTIALS_DIRECTORY` (systemd `LoadCredential=`).

## Protocol Summary

Connect to `/signal` over WebSocket (`ws://` or `wss://`) and send one UTF-8 JSON object per text frame (max 64 KiB):

### Room Membership

| Direction | Message | Behavior |
| --- | --- | --- |
| Client → server | `{"type":"create"}` | Create a room and join it (add `"invite":"..."` if required). |
| Client → server | `{"type":"join","room_code":"ABCDEFGH"}` | Join an existing room (`A–Z`, `2–7`). |
| Server → joining client | `{"type":"joined","room_code":"ABCDEFGH","peer_id":3,"peers":[2]}` | Assigns a peer ID (`>= 2`) and returns sorted existing peer IDs. Includes `"turn":{url,username,password}` when TURN is enabled. |
| Server → other members | `{"type":"peer_joined","peer_id":3}` | A peer entered the room. |
| Server → other members | `{"type":"peer_left","peer_id":3}` | A peer disconnected. |

### WebRTC Negotiation

Relay `offer`, `answer`, and `candidate` messages with a target peer ID (`to`) and positive `attempt` integer. The server validates the payload shape, ensures both peers are in the same room, attaches `"from"`, and forwards to `to`.

```json
{"type":"offer","to":3,"attempt":1,"payload":{"sdp":"..."}}
{"type":"answer","to":2,"attempt":1,"payload":{"sdp":"..."}}
{"type":"candidate","to":3,"attempt":1,"payload":{"mid":"0","mline_index":0,"candidate":"candidate:..."}}
```

### Errors

Application errors leave the WebSocket open: `invalid_message`, `invite_required`, `rate_limited`, `already_in_room`, `room_not_found`, `room_full`, `not_in_room`, `peer_not_found`, `internal_error`.

## Tests

```bash
cd signaling
go test -v ./...
```
