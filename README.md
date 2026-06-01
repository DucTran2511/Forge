# Forge

> A self-hosted PaaS built from Linux primitives. Push code, get a URL.

Forge turns a single Linux server into a Heroku-like deployment target. Developers push code via `git push forge main`, and Forge automatically detects the language, builds a container image, deploys with zero downtime, and routes traffic — all without Kubernetes, Docker Compose, or manual configuration.

## Quick Start

```bash
# Install Forge on a VPS
curl -fsSL https://get.forge.dev | sh

# Install the CLI
curl -fsSL https://get.forge.dev/cli | sh

# Create and deploy an app
forge create my-api
cd my-go-app
git remote add forge ssh://git@your-server:2222/my-api.git
git push forge main
# => https://my-api.your-server.com
```

## Features

- **Git push to deploy** — `git push forge main` triggers build + deploy
- **Automatic language detection** — Go, Python, Node.js, Java (Procfile supported)
- **Zero-downtime deploys** — rolling updates gated on health checks, automatic rollback on failure
- **Horizontal scaling** — `forge scale web=3` with round-robin load balancing
- **Real-time logs** — `forge logs -f` streams logs from all instances via SSE
- **Environment variables** — `forge config:set KEY=value` with encryption at rest
- **Custom domains + TLS** — automatic Let's Encrypt certificates via ACME
- **Resource isolation** — Linux cgroups v2 (CPU, memory, PID limits) prevent noisy neighbors
- **Rollbacks** — `forge rollback v3` instantly reverts to a previous release
- **Crash recovery** — automatic container restart with exponential backoff

## How It Works

```
git push forge main
      │
      ▼
┌─────────────┐     ┌──────────────┐     ┌──────────────┐     ┌────────────┐
│ Git Receive  │────▶│ Build        │────▶│ Process      │────▶│ Router     │
│ Server       │     │ Pipeline     │     │ Manager      │     │ (Proxy)    │
│              │     │              │     │              │     │            │
│ post-receive │     │ detect lang  │     │ start runc   │     │ route by   │
│ hook         │     │ build image  │     │ health check │     │ hostname   │
└─────────────┘     │ push to      │     │ rolling      │     │ load       │
                    │ registry     │     │ deploy       │     │ balance    │
                    └──────────────┘     └──────────────┘     └────────────┘
```

## CLI Commands

| Command | Description |
|---------|-------------|
| `forge create <name>` | Create a new app + git remote |
| `forge apps` | List all apps |
| `forge info` | Show app details |
| `forge config:set K=V` | Set environment variables (triggers restart) |
| `forge config:unset K` | Remove environment variable |
| `forge scale web=N` | Scale process types |
| `forge ps` | List running processes |
| `forge logs` | Show recent logs (last 100 lines) |
| `forge logs -f` | Stream real-time logs |
| `forge releases` | List deploy history |
| `forge rollback vN` | Rollback to version N |
| `forge domains:add HOST` | Add custom domain |
| `forge domains:remove HOST` | Remove custom domain |
| `forge destroy <name>` | Delete an app |

## Architecture

Forge runs as a single Go binary (`forged`) containing all components:

- **Git Server** — SSH server accepting `git push`, triggers builds via post-receive hooks
- **Build Pipeline** — Language detection, buildpack-based compilation, OCI image creation
- **Process Manager** — Container lifecycle (start/stop/health/restart) via `runc` with cgroup limits
- **Router** — Dynamic reverse proxy (`net/http/httputil`) with hostname-based routing, connection draining, WebSocket support
- **Log Aggregator** — Captures container stdout/stderr, ring buffer for recent logs, SSE for streaming

State is stored in PostgreSQL. Components communicate via Go channels (in-process) and `LISTEN/NOTIFY` (for Router updates).

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full deep-dive: database schema, API design, event flows, build pipeline internals, security model, and trade-off analysis.

## Requirements

- Linux (Ubuntu 22.04+ recommended)
- 2+ CPU cores, 4+ GB RAM
- PostgreSQL 16+
- `runc` (OCI container runtime)
- Root access (for namespaces and cgroups)

## Development

```bash
# Prerequisites: Go 1.22+, PostgreSQL 16, runc

# Clone
git clone https://github.com/DucTran2511/Forge.git
cd Forge

# Run locally (starts Forge + Postgres)
make dev

# Run tests
make test

# Build binaries
make build
# => bin/forged (server), bin/forge (CLI)
```

## Tech Stack

| Component | Technology |
|-----------|-----------|
| Language | Go 1.22+ |
| Database | PostgreSQL 16 |
| Container Runtime | runc (OCI) |
| Reverse Proxy | Go `net/http/httputil` |
| Git Server | Go SSH (`gliderlabs/ssh`) |
| TLS | Let's Encrypt (ACME) |
| Metrics | Prometheus |
| CLI | Go (Cobra) |

## Supported Languages

| Language | Detection | Build |
|----------|-----------|-------|
| Go | `go.mod` | `go build` |
| Python | `requirements.txt` | `pip install` |
| Node.js | `package.json` | `npm install && npm run build` |
| Java | `pom.xml` | `mvn package` |
| Custom | `Dockerfile` | `docker build` (fallback) |

## Project Status

🚧 **Under active development** — currently in the architecture and design phase.

## License

MIT
