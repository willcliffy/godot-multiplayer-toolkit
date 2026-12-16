# Hosting-Agnostic Deployment Guide

Deploy your Godot Web client, headless Linux dedicated server, and/or WebRTC signaling + `coturn` TURN relay to **any Ubuntu 22.04 or 24.04 server** using a single headless GDScript command.

This workflow is inspired by [Deploy Your Game Server to the Cloud in an Afternoon](https://blog.rushdownstudio.com/deploy-your-game-server-to-the-cloud-in-an-afternoon/), generalized to work on any VPS provider without vendor lock-in.

---

## 1. Prerequisites

### Remote Server (Any Provider)
You only need a basic **Ubuntu 22.04 or 24.04 LTS** VPS (e.g., DigitalOcean, Hetzner, Linode, Vultr, AWS Lightsail, or an old box on a public IP) with:
- **SSH access** via SSH key (`BatchMode=yes` / passwordless key auth, either `root@<host>` or a user with passwordless `sudo`).
- **A domain or subdomain** with a DNS `A` record pointing to the server's public IPv4 address (required so Caddy can automatically provision TLS certificates for `https://` and `wss://`, which browser Web exports require).
- **Ports open** in any cloud firewall if your provider has one outside the VM:
  - `22/tcp` (SSH)
  - `80/tcp`, `443/tcp` (Caddy HTTP/HTTPS + WebSocket proxy)
  - `<dedicated_port>/tcp` and `<dedicated_port>/udp` (default `9001`, if running a dedicated server)
  - `3478/tcp`, `3478/udp`, and `49160-49200/udp` (if running `coturn` TURN relay for P2P)

### Local Machine
- **Godot 4.x** with **Export Templates** installed matching your editor version (`Web` and `Linux` presets configured in `export_presets.cfg`).
- **OpenSSH** (`ssh` and `scp` on `PATH` — built into Windows 10/11, macOS, and Linux).
- **Go 1.23+** on `PATH` (only required if deploying `p2p` or `both` to cross-compile `signaling/`).

---

## 2. Configure (Optional)

Copy the example config if you don't want to pass `--host` and `--domain` on every command:

```bash
cp deploy/deploy.cfg.example deploy/deploy.cfg
```

`deploy/deploy.cfg` is gitignored so your server details stay local.

---

## 3. Deploy Commands

Run from the repository root using your Godot console binary (`--headless --script res://deploy/deploy.gd -- ...`):

### Dedicated Server + Web Client
Exports Web + Linux dedicated server, uploads them, installs Caddy + systemd service, and serves `https://game.example.com` + `wss://game.example.com/ws`:

```bash
godot --headless --script res://deploy/deploy.gd -- \
  --host=root@203.0.113.10 \
  --domain=game.example.com \
  --mode=dedicated \
  --port=9001
```

### P2P WebRTC + Signaling + coturn TURN + Web Client
Cross-compiles `signaling/`, exports Web, installs Caddy + `coturn` + signaling service, and exposes `wss://game.example.com/signal` + `turn:game.example.com:3478`:

```bash
godot --headless --script res://deploy/deploy.gd -- \
  --host=root@203.0.113.10 \
  --domain=game.example.com \
  --mode=p2p
```

After a `p2p` deploy, retrieve the generated invite token from the server:

```bash
ssh root@203.0.113.10 cat /etc/godot-mp/invite-token
```

Share `https://game.example.com/#invite=<token>` with playtesters (or set `GMT_INVITE_TOKEN=<token>` for native desktop builds).

### Dry Run (Validate Without Changing Anything)
```bash
godot --headless --script res://deploy/deploy.gd -- \
  --host=root@203.0.113.10 \
  --domain=game.example.com \
  --mode=both \
  --dry-run
```

---

## 4. Operations & Troubleshooting

- **Check dedicated server logs**:
  `ssh root@203.0.113.10 journalctl -u godot-mp-server -f`
- **Check signaling logs**:
  `ssh root@203.0.113.10 journalctl -u godot-mp-signaling -f`
- **Check coturn logs**:
  `ssh root@203.0.113.10 journalctl -u coturn -f`
- **Rotate invite token**:
  ```bash
  ssh root@203.0.113.10 "openssl rand -hex 32 > /etc/godot-mp/invite-token && systemctl restart godot-mp-signaling"
  ```
- **Optional GodotTaskRunner integration**:
  If you use Godot Task Runner, point a `NEW_PROCESS_GDSCRIPT` task at `res://deploy/task_runner_deploy.gd` and configure `deploy/deploy.cfg`.
