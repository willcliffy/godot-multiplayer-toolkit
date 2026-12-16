# Containers (`Containerfile` + `compose.yml`)

Self-contained, multi-arch (`linux/amd64`, `linux/arm64`) OCI container definitions for running and exporting `godot-multiplayer-toolkit` locally with Docker or Podman, or deploying to container platforms (Fly.io, Railway, Render, Cloud Run, DigitalOcean App Platform, GameLift Containers, etc.).

> **Choosing `containers/` vs `deploy/`:**
> - Use [`deploy/`](../deploy/README.md) if you want zero Docker on a plain Ubuntu VPS (native Linux server + host `systemd` + host `caddy` + host `coturn`).
> - Use `containers/` if you want reproducible local Compose stacks, containerized CI/exports without installing Godot on the host, or PaaS container deployments.

---

## Quick Start with Compose

From the repository root, choose one of the three profiles:

```bash
# 1. Dedicated server + Caddy Web client
#    Web: http://localhost:8080  |  Game server: port 9001 (and ws://localhost:8080/ws)
docker compose --profile dedicated up --build

# 2. P2P WebRTC signaling + Caddy Web client (no TURN)
#    Web: http://localhost:8080  |  Signaling: ws://localhost:8080/signal (and :8081)
docker compose --profile p2p up --build

# 3. P2P WebRTC signaling + local coturn TURN relay + Caddy Web client
#    Web: http://localhost:8080  |  Signaling: :8080/signal  |  TURN: turn:127.0.0.1:3478
docker compose --profile p2p-turn up --build
```

*(Podman users can swap `docker compose` for `podman compose`.)*

> **Security note:** `containers/dev-credentials/turn-secret` and `containers/turnserver.conf` contain a hardcoded static secret (`0123456789abcdef...`) strictly for local `p2p-turn` development. Never reuse this secret in production.

---

## Standalone Image Builds

Override `GODOT_VERSION` to match the Godot version your project targets:

```bash
# Headless dedicated server (exports both binary and .pck, runs as non-root user)
docker build -f containers/Containerfile.server --build-arg GODOT_VERSION=4.7.2 -t godot-mp-server .
docker run --rm -p 9001:9001/tcp -p 9001:9001/udp godot-mp-server --port=9001

# WebRTC signaling binary (~distroless nonroot)
docker build -f containers/Containerfile.signaling -t godot-mp-signaling .
docker run --rm -p 8080:8080 godot-mp-signaling

# Web export served by caddy:2-alpine with COOP/COEP headers and /healthz
docker build -f containers/Containerfile.web --build-arg GODOT_VERSION=4.7.2 -t godot-mp-web .
docker run --rm -p 8080:8080 godot-mp-web
```

`Containerfile.web` uses `containers/Caddyfile`, which serves `/healthz` (`200 ok`), sets `Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp`, and reverse-proxies `/signal` and `/ws` (configurable via `SIGNALING_UPSTREAM` and `SERVER_UPSTREAM`).

---

## Advanced Patterns

### Multi-Stage Native GDExtension Builds (Rust / C++)
If your project includes a custom native GDExtension (for example compiled with Rust or C++), insert a builder stage before the `exporter` stage in `Containerfile.server` and copy the compiled `.so` into `addons/<YourAddon>/bin/` before running `godot --headless --export-release`, as well as into the final runtime stage if your export preset does not bundle it automatically.

### Multi-Room / Lobby Path Routing Behind One Proxy
To host multiple dedicated server instances behind a single domain (for example one lobby server plus multiple match rooms), add additional `server-*` services to `compose.yml` and route distinct WebSocket paths in `containers/Caddyfile`:

```caddyfile
handle /lobby {
	reverse_proxy lobby:9001
}
handle /room1 {
	reverse_proxy server-one:9001
}
```
