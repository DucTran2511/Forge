# Architecture

This document describes the target technical design for Forge. It is written as
a design guide for implementation, not as a claim that every component already
exists.

## Design Goals

- Keep the platform understandable as a single-server system.
- Make the core deploy loop reliable before expanding feature scope.
- Use Linux primitives directly enough to learn from them: processes, files,
  cgroups, namespaces, sockets, and signals.
- Avoid Kubernetes and the Docker daemon as required runtime dependencies.
- Prefer boring control-plane state in PostgreSQL over hidden local state.

## Non-Goals

- Running untrusted third-party workloads in the MVP.
- Multi-node scheduling in the MVP.
- Built-in databases, queues, object storage, billing, or team management.
- Replacing Kubernetes for large organizations.
- Full buildpack compatibility with Heroku or Cloud Native Buildpacks.

## System Shape

Forge is planned as two binaries:

- `forged`: server daemon containing the API, Git receive server, build worker,
  runtime manager, router, and log collector.
- `forge`: CLI client that talks to the HTTP API and configures the Git remote.

```text
Developer
  |
  | forge CLI / HTTP API
  | git push over SSH
  v
+-------------------------------------------------------+
| forged                                                |
|                                                       |
|  API server        Git receive server                 |
|      |                    |                           |
|      +--------+-----------+                           |
|               v                                       |
|          Build queue                                  |
|               v                                       |
|          Build worker -> image/artifact store         |
|               v                                       |
|          Runtime manager -> runc containers           |
|               v                                       |
|          Router -> healthy app instances              |
|                                                       |
|          Log collector -> recent logs / files         |
+-------------------------------------------------------+
                |
                v
           PostgreSQL
```

## Runtime Assumptions

Forge has two implementation tracks:

| Track | Purpose | Runtime stance |
|-------|---------|----------------|
| MVP | prove the deploy loop quickly | trusted apps, one host, unique local ports |
| Hardened | production-quality isolation | network namespaces, cgroups, seccomp, firewall rules |

For the MVP, apps are assumed to be owned by the server operator. That keeps the
first milestone focused on builds, deploys, routing, and process reconciliation.

For the hardened target, each app instance should run with:

- its own PID, mount, UTS, IPC, and network namespaces
- cgroups v2 limits for memory, CPU, and process count
- non-root user inside the container
- read-only root filesystem except declared writable paths
- restricted syscall profile
- no route to Forge internal services such as PostgreSQL or the internal API

The exact networking implementation is an open design item. The likely path is
a Linux bridge with per-container veth pairs and firewall rules. A simpler
loopback/host-port strategy is acceptable for the first trusted MVP.

## Core Components

### API Server

The API server is the control plane for the CLI and internal components.

Responsibilities:

- app lifecycle: create, list, inspect, destroy
- environment variables
- process formation and scaling
- builds and releases
- logs and log streaming
- domains and routing metadata
- authentication and request IDs

The CLI should stay thin. Most validation and orchestration belongs in the
server so behavior is consistent across CLI, scripts, and future integrations.

### Git Receive Server

The Git receive server accepts pushes over SSH and turns them into build jobs.

Flow:

1. User pushes to `ssh://git@host:2222/<app>.git`.
2. Forge authenticates the SSH key and resolves the app.
3. Forge stores the pushed source snapshot under `/var/forge/sources`.
4. Forge inserts a queued build row in PostgreSQL.
5. The build worker picks up the job asynchronously.

Open item: choose between shelling out to Git binaries against bare repositories
or using a Go Git library. Shelling out is less elegant but more compatible with
real Git clients.

### Build Worker

The build worker turns source into a runnable app image or runtime bundle.

MVP build support:

| Language | Detection | Build | Run command |
|----------|-----------|-------|-------------|
| Go | `go.mod` | `go build` | from `Procfile` or generated default |

Later build support:

| Language | Detection | Build |
|----------|-----------|-------|
| Python | `requirements.txt`, `pyproject.toml` | install dependencies and run declared process |
| Node.js | `package.json` | install dependencies and run declared process |
| Java | `pom.xml`, `build.gradle` | build jar and run declared process |
| Custom | `Dockerfile` | Dockerfile-compatible fallback |

Build constraints:

- hard timeout (default: 10 minutes)
- limited CPU (2 cores) and memory (2 GB)
- source mounted read-only
- no access to Forge internal services
- captured build logs
- deterministic release reference tied to the Git SHA

The MVP can use a simple image or rootfs assembly path. The hardened target
should produce OCI-compatible bundles that can be started by `runc`.

### Runtime Manager

The runtime manager reconciles desired state with actual state.

Desired state:

- app should run release `vN`
- process type `web` should have `N` instances
- each instance should expose `$PORT`

Actual state:

- running process IDs
- allocated ports
- health status
- restart count
- current release

Responsibilities:

- allocate and release ports
- start and stop app instances
- write runtime bundle/configuration
- run health checks
- restart crashed instances with backoff
- perform rolling deploys
- remove stale runtime state after daemon restart

Port allocation:

- port pool range: 49152–65535 (IANA dynamic/ephemeral range)
- allocation: sequential scan of unused ports tracked in PostgreSQL
- ports are released back to the pool when a container stops
- `web` processes always receive a port; `worker` processes do not

Rolling deploy target:

1. Start new instance for the new release.
2. Wait for startup grace period (30 seconds) and health checks.
3. Add the new instance to the route table.
4. Stop sending new traffic to the old instance (mark as `draining`).
5. Wait for in-flight requests to drain (timeout: 30 seconds).
6. Force-stop the old instance if drain timeout expires.
7. If the new instance never becomes healthy, keep the old release active
   and mark the new release as `failed`.

### Router

The router is a dynamic reverse proxy that maps hostnames to healthy app
instances.

Responsibilities:

- route `app.example.com` to the matching app
- load-balance across healthy `web` instances
- stop routing to unhealthy or draining instances
- expose request IDs to downstream apps
- support connection draining for deploys

MVP routing can serve HTTP locally. TLS and custom domains are later milestones.

Route table updates should be in-process while all components live in one
daemon. PostgreSQL remains the source of truth, and `LISTEN/NOTIFY` can be used
later if router and runtime components split into separate processes.

### Log Collector

The log collector captures stdout and stderr from running app instances.

MVP behavior:

- keep a recent in-memory ring buffer per app
- write log files under `/var/forge/logs/<app>/`
- expose recent logs through the API
- stream logs to the CLI through Server-Sent Events

Target display format:

```text
2026-06-02T10:30:45Z app[web.1]: GET /health 200 1ms
```

### PostgreSQL Store

PostgreSQL is the source of truth for control-plane state. Local files contain
large artifacts such as source archives, runtime bundles, images, and logs.

## Data Model

The schema below is a target shape. Migrations should be introduced as the
implementation lands.

```sql
CREATE TABLE users (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    email           TEXT NOT NULL UNIQUE,
    name            TEXT NOT NULL,
    api_key_hash    TEXT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE ssh_keys (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id         UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    public_key      TEXT NOT NULL UNIQUE,
    fingerprint     TEXT NOT NULL UNIQUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE apps (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id        UUID NOT NULL REFERENCES users(id),
    name            TEXT NOT NULL UNIQUE,
    repo_path       TEXT NOT NULL,
    default_domain  TEXT NOT NULL UNIQUE,
    status          TEXT NOT NULL DEFAULT 'created'
                    CHECK (status IN ('created', 'deploying', 'running', 'stopped', 'errored')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE env_vars (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id          UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    key             TEXT NOT NULL,
    encrypted_value TEXT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (app_id, key)
);

CREATE TABLE builds (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id          UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    source_sha      TEXT NOT NULL,
    source_path     TEXT NOT NULL,
    status          TEXT NOT NULL DEFAULT 'queued'
                    CHECK (status IN ('queued', 'building', 'succeeded', 'failed', 'canceled')),
    image_ref       TEXT,
    buildpack       TEXT,
    build_log_path  TEXT,
    error_message   TEXT,
    started_at      TIMESTAMPTZ,
    finished_at     TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_builds_app ON builds (app_id, created_at DESC);
CREATE INDEX idx_builds_queued ON builds (status) WHERE status = 'queued';

CREATE TABLE releases (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id          UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    version         INTEGER NOT NULL,
    build_id        UUID NOT NULL REFERENCES builds(id),
    status          TEXT NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending', 'deploying', 'active', 'superseded', 'failed')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    activated_at    TIMESTAMPTZ,
    deactivated_at  TIMESTAMPTZ,
    UNIQUE (app_id, version)
);

CREATE UNIQUE INDEX idx_releases_one_active
    ON releases (app_id)
    WHERE status = 'active';

CREATE TABLE process_formation (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id          UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    process_type    TEXT NOT NULL,
    quantity        INTEGER NOT NULL DEFAULT 1 CHECK (quantity >= 0),
    command         TEXT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (app_id, process_type)
);

CREATE TABLE containers (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id          UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    release_id      UUID NOT NULL REFERENCES releases(id),
    process_type    TEXT NOT NULL,
    instance_num    INTEGER NOT NULL,
    runtime_id      TEXT NOT NULL UNIQUE,
    bundle_path     TEXT NOT NULL,
    port            INTEGER,
    pid             INTEGER,
    status          TEXT NOT NULL DEFAULT 'starting'
                    CHECK (status IN ('starting', 'running', 'draining', 'stopping', 'stopped', 'crashed')),
    health_status   TEXT NOT NULL DEFAULT 'unknown'
                    CHECK (health_status IN ('unknown', 'healthy', 'unhealthy')),
    restart_count   INTEGER NOT NULL DEFAULT 0,
    started_at      TIMESTAMPTZ,
    stopped_at      TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- web processes must have a port; workers do not
    CONSTRAINT chk_web_has_port CHECK (
        process_type != 'web' OR port IS NOT NULL
    )
);

CREATE INDEX idx_containers_app_healthy
    ON containers (app_id, process_type)
    WHERE status = 'running' AND health_status = 'healthy';

CREATE INDEX idx_containers_active
    ON containers (app_id)
    WHERE status IN ('starting', 'running', 'draining');

CREATE TABLE domains (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id          UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    hostname        TEXT NOT NULL UNIQUE,
    verified        BOOLEAN NOT NULL DEFAULT false,
    tls_status      TEXT NOT NULL DEFAULT 'disabled'
                    CHECK (tls_status IN ('disabled', 'pending', 'active', 'failed')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE activity_log (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id          UUID REFERENCES apps(id) ON DELETE SET NULL,
    user_id         UUID REFERENCES users(id) ON DELETE SET NULL,
    action          TEXT NOT NULL,
    details         JSONB,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
```

## API Sketch

All public endpoints use `Authorization: Bearer <api_key>`.

```text
POST   /api/v1/apps
GET    /api/v1/apps
GET    /api/v1/apps/:name
DELETE /api/v1/apps/:name

GET    /api/v1/apps/:name/config
PUT    /api/v1/apps/:name/config
DELETE /api/v1/apps/:name/config/:key

GET    /api/v1/apps/:name/builds
GET    /api/v1/apps/:name/releases
POST   /api/v1/apps/:name/releases/:version/rollback

GET    /api/v1/apps/:name/formation
PATCH  /api/v1/apps/:name/formation

GET    /api/v1/apps/:name/logs
GET    /api/v1/apps/:name/logs/stream
```

Internal endpoints should bind only to localhost or an internal listener:

```text
POST /internal/builds
POST /internal/health
POST /internal/router/reload
```

Error response format:

```json
{
  "error": {
    "code": "app_not_found",
    "message": "App 'my-api' does not exist",
    "request_id": "req_abc123"
  }
}
```

All error responses should follow this structure. The `code` field is a
machine-readable identifier. The `request_id` ties the error to the
corresponding server log entry.

## CLI Sketch

```text
forge login
forge create <name>
forge apps
forge info
forge config
forge config:set KEY=value
forge config:unset KEY
forge ps
forge logs
forge logs -f
forge releases
forge rollback vN
forge destroy <name>
```

Commands that run inside a Git worktree should infer the app from the `forge`
remote when possible.

## Filesystem Layout

```text
/var/forge/
  repos/          bare Git repositories
  sources/        archived source snapshots
  images/         local image/rootfs artifacts
  bundles/        runc runtime bundles
  logs/           app log files
  tmp/            build and deploy scratch space
```

## Security Model

MVP security:

- API keys are stored as hashes and shown only once.
- SSH keys are registered per user.
- Environment values are encrypted at rest.
- The internal API is not exposed publicly.
- App ports are not exposed directly to the internet.

Hardened target:

- network namespace isolation
- cgroups v2 limits
- seccomp profile
- non-root runtime user
- read-only root filesystem
- firewall rules blocking access to Forge internals
- build sandbox with outbound allowlist for package registries

## Observability

The daemon should expose:

- structured JSON logs for Forge itself
- app logs through the log collector
- `/healthz` for daemon health
- `/metrics` for Prometheus-compatible metrics

Initial metrics:

```text
forge_builds_total{status}
forge_build_duration_seconds{buildpack}
forge_containers_running{app,process}
forge_container_restarts_total{app}
forge_http_requests_total{app,status}
forge_http_request_duration_seconds{app}
forge_port_pool_available
forge_disk_usage_bytes{type}
```

## Tradeoffs

### `runc` Instead of Docker

`runc` keeps Forge close to OCI runtime primitives and avoids depending on a
Docker daemon. The cost is that Forge must own image unpacking, bundle creation,
network setup, cgroups, logs, and cleanup. This is acceptable for the project
goal, but it should be staged carefully.

### Custom Router Instead of Nginx/Caddy

A Go router integrates cleanly with runtime state and connection draining. It is
not as battle-tested as Nginx or Caddy, so the MVP should keep routing simple and
add edge cases gradually.

### PostgreSQL Instead of SQLite

PostgreSQL gives reliable concurrent state management and future `LISTEN/NOTIFY`
support. SQLite would reduce dependencies but complicate concurrent workers and
future component splitting.

### Single Daemon Instead of Microservices

A single daemon keeps deployment simple and makes the first implementation much
easier to reason about. Components can be split later only if the system outgrows
one process.

## Open Technical Decisions

- Git implementation: shell out to Git or use a Go Git library.
- Build artifact format for the first Go MVP.
- MVP networking: host ports first or bridge network from the start.
- How much of OCI image assembly to implement versus using Buildah during early
  development.
- Exact health check configuration format.
- Whether app names are globally unique or scoped per owner.
