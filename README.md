# Forge

> A self-hosted PaaS for a single Linux server. Push code, get a URL.

Forge is an in-progress backend systems project that aims to turn one Linux VPS
into a small Heroku-like deployment target. The intended workflow is simple:
create an app, push code over Git, let Forge build and run it, then serve it at
a predictable hostname.

The project is currently in the design/prototype phase. The public installer,
CLI, daemon, and build pipeline are planned but not implemented in this
repository yet.

## Product Idea

Small teams and solo developers often choose between expensive managed PaaS
products, manual VPS administration, or Kubernetes complexity. Forge targets the
middle ground: a lightweight platform that gives useful PaaS ergonomics while
remaining understandable enough to run on one server.

The first version is intentionally narrow:

- one Linux server
- one operator account
- Go web applications first
- Git push deployments
- HTTP routing by app hostname
- basic logs, environment variables, health checks, and rollback

See [docs/OVERVIEW.md](docs/OVERVIEW.md) for the full product overview.

## Planned Workflow

Once the MVP is implemented, the user experience should look like this:

```bash
forge create my-api
git remote add forge ssh://git@your-server:2222/my-api.git
git push forge main

# Forge builds, starts, health-checks, and routes the app.
curl http://my-api.localhost:8080/health
```

## MVP Scope

Forge will first prove the core deployment loop before adding broad language
support or production polish.

| Area | MVP | Later |
|------|-----|-------|
| Runtime | `runc` containers on one Linux host | stronger isolation, multi-node support |
| Build support | Go apps | Python, Node.js, Java, Dockerfile fallback |
| Routing | HTTP reverse proxy by hostname | custom domains, ACME TLS, WebSocket support |
| Operations | logs, health checks, rollback | metrics dashboard, alerts, add-ons |
| Users | single operator | teams, roles, audit controls |

Detailed requirements live in [docs/PRD.md](docs/PRD.md).

## Architecture

Forge is planned as a single Go daemon, `forged`, plus a thin CLI, `forge`.

```text
git push
   |
   v
Git receive server -> build worker -> runtime manager -> router
        |                |                |              |
        +----------------+----------------+--------------+
                         |
                    PostgreSQL
```

Core components:

- **API server**: app, config, release, log, and formation endpoints
- **Git receive server**: accepts pushes and creates build jobs
- **Build worker**: detects app type and produces a runnable artifact/image
- **Runtime manager**: starts, stops, health-checks, and reconciles containers
- **Router**: proxies traffic to healthy app instances
- **Log collector**: captures stdout/stderr and streams recent logs
- **PostgreSQL store**: source of truth for apps, builds, releases, and runtime state

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the technical design.

## Documentation

- [Product overview](docs/OVERVIEW.md): problem, users, positioning, and non-goals
- [PRD](docs/PRD.md): goals, requirements, acceptance criteria, and open questions
- [Roadmap](docs/ROADMAP.md): phased execution plan with completion checks
- [Phase 1 guide](docs/PHASE_1.md): deep implementation guide for the control plane skeleton
- [Architecture](docs/ARCHITECTURE.md): components, data model, flows, and tradeoffs
- [Decisions](docs/DECISIONS.md): architecture decision records with context and rationale
- [Contributing](CONTRIBUTING.md): contribution guidelines

## Planned Tech Stack

| Component | Planned Choice |
|-----------|----------------|
| Language | Go |
| CLI | Cobra |
| API | Go HTTP router, likely Chi |
| Database | PostgreSQL 16 |
| Runtime | `runc` and cgroups v2 |
| Routing | Go reverse proxy |
| Logs | in-memory ring buffer plus file retention |
| Metrics | Prometheus-compatible endpoint |

## Why Not Just Use X?

| Alternative | How it differs from Forge |
|-------------|--------------------------|
| **Dokku** | Wraps Docker, Nginx, and Herokuish. Forge builds from Linux primitives for educational and portfolio value. |
| **Coolify** | Full-featured production PaaS. Forge is intentionally minimal — one binary, one server, understandable internals. |
| **Docker Compose** | No git-push deploy, no hostname routing, no health-check-gated releases, no rollback. |
| **Kubernetes** | Designed for multi-node clusters. Massive operational overhead for running a few small apps on one VPS. |
| **Raw VPS + scripts** | Works, but every app needs manual deployment, routing, TLS, log management, and restart logic. |

Forge is a learning and portfolio project. It is not trying to replace mature
platforms on features. Its value is a focused combination of Heroku-style UX,
direct use of Linux runtime primitives, and a codebase small enough to fully
understand.

## Current Status

Forge is not ready to install or run. The next milestone is a minimal
implementation that can create one app, accept a Git push, build a Go HTTP
server, run it on a local port, and route traffic to it.

## License

MIT
