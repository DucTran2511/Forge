# Forge — Architecture Deep-Dive

> A PaaS platform built from Linux primitives. `git push` → build → deploy → route → scale.

---

## Table of Contents

1. [System Overview](#system-overview)
2. [System Architecture](#system-architecture)
3. [Core Components](#core-components)
4. [Build Pipeline](#build-pipeline)
5. [Routing Mesh](#routing-mesh)
6. [Process Manager](#process-manager)
7. [Log Aggregation](#log-aggregation)
8. [Database Schema](#database-schema)
9. [API Design](#api-design)
10. [CLI Design](#cli-design)
11. [Event / Message Flow](#event--message-flow)
12. [Folder Structure](#folder-structure)
13. [MVP Roadmap](#mvp-roadmap)
14. [Infrastructure Plan](#infrastructure-plan)
15. [CI/CD Plan](#cicd-plan)
16. [Observability Plan](#observability-plan)
17. [Security Plan](#security-plan)
18. [Trade-Off Analysis](#trade-off-analysis)
19. [Demo Scenario](#demo-scenario)
20. [Resume Bullet Points](#resume-bullet-points)
21. [Interview Explanation](#interview-explanation)
22. [README Outline](#readme-outline)

---

## System Overview

### What Forge Is

Forge is a **self-hosted Platform-as-a-Service** (PaaS) that turns a Linux server into a Heroku-like deployment target. Developers push code via `git push forge main`, and Forge automatically:

1. **Detects** the language/framework (Go, Python, Node.js, Java)
2. **Builds** a container image using buildpacks (not Dockerfiles)
3. **Deploys** the container with zero-downtime rolling updates
4. **Routes** traffic via a dynamic reverse proxy (`app-name.forge.yourdomain.com`)
5. **Scales** horizontally (`forge scale web=3`)
6. **Streams** logs in real-time (`forge logs -f`)

### What Makes This Impressive

This is NOT a Docker wrapper. Forge builds these systems from scratch:

- **Build pipeline**: Git receive hooks → language detection → container image building
- **Process manager**: Container lifecycle management with health checks, restart policies, resource limits (cgroups)
- **Routing mesh**: Dynamic reverse proxy that discovers containers and routes by hostname
- **Log aggregation**: Real-time log collection from all containers into a queryable stream
- **Zero-downtime deploys**: Rolling updates with health check gates and connection draining
- **Multi-tenancy**: Resource isolation via Linux cgroups so one app can't kill others

### Problem Statement

Small teams and solo developers face a painful choice:

- **Heroku/Railway/Render**: Easy but expensive ($7-25/dyno/month, costs explode with scale)
- **Raw VPS + Docker**: Cheap but requires manual deployment, routing, SSL, log management, scaling
- **Kubernetes**: Powerful but massive operational overhead for small teams

Forge fills the gap: **Heroku UX on your own infrastructure, at VPS cost ($5-20/month).**

### Target Users

- Solo developers who outgrew Heroku's free tier
- Small startups (2-10 engineers) who want PaaS UX without PaaS cost
- DevOps engineers who want a lightweight internal platform
- Hobbyists running multiple side projects on a single VPS

---

## System Architecture

### High-Level Architecture

```
                                    ┌─────────────────────────────────────────────┐
                                    │              Forge Server (Linux VPS)        │
                                    │                                             │
   Developer                        │  ┌─────────────┐    ┌──────────────────┐   │
   ┌──────────┐   git push          │  │  Git Receive │───▶│  Build Pipeline  │   │
   │  forge    │─────────────────────┼─▶│  Server      │    │  (Builder)       │   │
   │  CLI      │   HTTP API          │  └─────────────┘    └────────┬─────────┘   │
   │          │─────────────────────┼─▶┌─────────────┐             │              │
   └──────────┘                     │  │  API Server  │             ▼              │
                                    │  │  (Control    │    ┌──────────────────┐    │
                                    │  │   Plane)     │    │  Container       │    │
                                    │  └──────┬──────┘    │  Registry        │    │
                                    │         │            │  (Local OCI)     │    │
                                    │         ▼            └────────┬─────────┘    │
   Internet                         │  ┌─────────────┐             │              │
   ┌──────────┐   HTTPS             │  │  Process     │◀────────────┘              │
   │  Users   │─────────────────────┼─▶│  Manager     │                           │
   └──────────┘                     │  │  (Scheduler) │                           │
                │                   │  └──────┬──────┘                            │
                │                   │         │ start/stop/health                  │
                │                   │         ▼                                    │
                │                   │  ┌─────────────────────────────────────┐     │
                │    ┌──────────┐   │  │  Container Pool                    │     │
                └───▶│  Router  │───┼─▶│  ┌───────┐ ┌───────┐ ┌───────┐   │     │
                     │  (Proxy) │   │  │  │ app-1 │ │ app-1 │ │ app-2 │   │     │
                     └──────────┘   │  │  │ web.1 │ │ web.2 │ │ web.1 │   │     │
                                    │  │  └───────┘ └───────┘ └───────┘   │     │
                                    │  └─────────────────────────────────────┘     │
                                    │                                             │
                                    │  ┌─────────────┐    ┌──────────────────┐    │
                                    │  │  Log         │    │  PostgreSQL      │    │
                                    │  │  Aggregator  │    │  (State Store)   │    │
                                    │  └─────────────┘    └──────────────────┘    │
                                    └─────────────────────────────────────────────┘
```

### Component Interaction

```
git push ──▶ Git Receive Hook ──▶ Build Queue (PostgreSQL)
                                       │
                                       ▼
                                 Build Worker
                                       │
                              ┌────────┼────────┐
                              ▼        ▼        ▼
                          Detect    Build     Push to
                          Lang      Image     Registry
                                       │
                                       ▼
                                 Deploy Trigger
                                       │
                              ┌────────┼────────┐
                              ▼        ▼        ▼
                          Pull      Start     Update
                          Image     Container Router
                                       │
                                       ▼
                                 Health Check
                                       │
                              ┌────────┴────────┐
                              ▼                  ▼
                          Pass: drain          Fail: rollback
                          old container        to previous
```

---

## Core Components

### 1. Git Receive Server

**Purpose**: Accept `git push` and trigger builds.

**How it works**:
- Forge creates a bare git repository per app on the server (`/var/forge/repos/<app-name>.git`)
- A `post-receive` hook fires on every push
- The hook extracts the pushed commit, tarballs the source, and enqueues a build job

**Implementation details**:
```
/var/forge/repos/
├── my-api.git/
│   └── hooks/
│       └── post-receive    # Shell script that calls Forge API
├── my-web.git/
│   └── hooks/
│       └── post-receive
```

The `post-receive` hook:
1. Reads stdin to get `<old-sha> <new-sha> <ref>`
2. Archives the repo at `<new-sha>` into a tarball
3. POSTs to the Forge API: `POST /internal/builds` with the tarball + app metadata
4. Returns the build ID to the developer's terminal

**Key decisions**:
- Use bare git repos (not working trees) — lighter weight, standard for remote repos
- Hook calls HTTP API rather than doing build inline — decouples git from build pipeline
- Store tarballs in `/var/forge/sources/<app>/<sha>.tar.gz` for build reproducibility

### 2. Build Pipeline (Builder)

**Purpose**: Turn source code into a runnable container image.

**Language detection** (Buildpack-style):
```
Detect language by file presence:
  go.mod          → Go buildpack
  requirements.txt / pyproject.toml → Python buildpack
  package.json    → Node.js buildpack
  pom.xml / build.gradle → Java buildpack
  Dockerfile      → Raw Dockerfile build (fallback)
```

**Build process per language**:

| Language | Detection File | Build Command | Run Command |
|----------|---------------|---------------|-------------|
| Go | `go.mod` | `go build -o /app/server ./cmd/...` | `/app/server` |
| Python | `requirements.txt` | `pip install -r requirements.txt` | `python app.py` or from `Procfile` |
| Node.js | `package.json` | `npm install && npm run build` | `npm start` or from `Procfile` |
| Java | `pom.xml` | `mvn package -DskipTests` | `java -jar target/*.jar` |

**Procfile support**:
```
# Procfile
web: ./server --port $PORT
worker: python worker.py
clock: python scheduler.py
```

**Image building**:
- Use OCI container images (built via `buildah` or direct OCI image assembly)
- Each build produces a tagged image: `forge-registry/app-name:sha-abc123`
- Store images in a local OCI registry (file-based, no Docker Hub dependency)
- Build runs inside a sandboxed container (builder doesn't have host access)

**Build states**:
```
QUEUED → BUILDING → SUCCEEDED → DEPLOYED
                  → FAILED
```

**Build isolation**:
- Each build runs in its own container with:
  - Read-only source mount
  - Writable `/tmp` and `/app` overlay
  - CPU limit: 2 cores
  - Memory limit: 2 GB
  - Timeout: 10 minutes
  - No network access to internal services (only package registries)

### 3. Routing Mesh (Dynamic Reverse Proxy)

**Purpose**: Route `app-name.forge.example.com` to the correct container(s).

**Architecture**:
```
                Internet
                   │
                   ▼
            ┌──────────────┐
            │   TLS        │
            │   Termination│  (Let's Encrypt / ACME)
            └──────┬───────┘
                   │
                   ▼
            ┌──────────────┐
            │   Router     │  Go reverse proxy (net/http/httputil)
            │              │
            │   Route Table│
            │   ┌────────────────────────────────┐
            │   │ my-api.forge.dev → [ctr:8001]  │
            │   │ my-web.forge.dev → [ctr:8002,  │
            │   │                     ctr:8003]  │
            │   │ blog.forge.dev   → [ctr:8004]  │
            │   └────────────────────────────────┘
            └──────────────┘
                   │
          ┌────────┼────────┐
          ▼        ▼        ▼
       [ctr:8001] [ctr:8002] [ctr:8003]
```

**How routing works**:
1. Request arrives at Router with `Host: my-api.forge.example.com`
2. Router extracts subdomain (`my-api`)
3. Looks up app in route table → finds list of container endpoints
4. Round-robin (or least-connections) load balances across endpoints
5. Proxies request to chosen container

**Route table updates**:
- Process Manager notifies Router via internal channel when containers start/stop
- Router watches PostgreSQL `LISTEN/NOTIFY` for route changes
- Route table is in-memory (rebuilt on Router restart from DB)

**Key features**:
- **WebSocket support**: Detect `Upgrade: websocket` header, switch to bidirectional proxy
- **Connection draining**: On deploy, stop sending new requests to old containers, wait for in-flight requests to complete (30s timeout), then kill
- **Health-based routing**: Only route to containers that pass health checks
- **Custom domains**: Users can add `CNAME myapp.com → my-api.forge.example.com`, Router matches on custom domain too
- **TLS termination**: Automatic Let's Encrypt certificates via ACME (HTTP-01 challenge)

**Implementation**: Built as a Go `net/http/httputil.ReverseProxy` with a custom `Director` function that reads the route table.

### 4. Process Manager

**Purpose**: Start, stop, restart, scale, and health-check containers.

**Container runtime**:
- Use `runc` (OCI runtime) directly — NOT Docker daemon
- Forge creates OCI runtime bundles from built images
- Each container gets its own Linux namespaces (PID, NET, MNT, UTS, IPC)
- Resource limits via cgroups v2:
  - CPU: configurable (default 0.5 cores per process)
  - Memory: configurable (default 512 MB per process)
  - PIDs: max 256 per container

**Process lifecycle**:
```
                    forge deploy
                         │
                         ▼
                    ┌─────────┐
         ┌────────▶│ STARTING │
         │         └────┬─────┘
         │              │ health check passes
         │              ▼
         │         ┌─────────┐
    restart ◀──────│ RUNNING  │──────▶ crash detected
    (manual or     └────┬─────┘        │
     auto)              │              ▼
         │         stop/deploy    ┌──────────┐
         │              │        │ CRASHED   │
         │              ▼        └─────┬─────┘
         │         ┌─────────┐         │ auto-restart
         │         │ STOPPING │        │ (max 5 in 10min)
         │         └────┬─────┘        │
         │              │              │
         │              ▼              │
         │         ┌─────────┐         │
         └─────────│ STOPPED  │◀───────┘ (if restart limit hit)
                   └──────────┘
```

**Health checks**:
- HTTP health check: `GET /health` on the container's `$PORT`, expect 2xx
- TCP health check: Can establish TCP connection to `$PORT`
- Check interval: 10 seconds
- Unhealthy threshold: 3 consecutive failures
- Healthy threshold: 2 consecutive successes
- Startup grace period: 30 seconds (no health checks during startup)

**Scaling**:
```bash
forge scale web=3 worker=2
```
- Process Manager ensures exactly N instances of each process type
- New instances get sequential IDs: `web.1`, `web.2`, `web.3`
- Each instance gets a unique port allocation from a port pool
- Router is notified of new endpoints

**Zero-downtime deploys** (rolling update):
1. Start new container(s) with new image
2. Wait for health checks to pass
3. Add new containers to Router
4. Remove old containers from Router (stop sending new traffic)
5. Wait for in-flight requests to drain (30s timeout)
6. Kill old containers
7. If new containers fail health checks → rollback: keep old containers, mark deploy as failed

**Port allocation**:
- Forge manages a port pool: 49152–65535
- Each container gets a unique port from the pool
- Port is passed to the app as `$PORT` environment variable
- Port is released back to pool when container stops

### 5. Log Aggregation

**Purpose**: Collect stdout/stderr from all containers, stream in real-time, store for querying.

**Architecture**:
```
  ┌─────────┐ ┌─────────┐ ┌─────────┐
  │ app-1   │ │ app-1   │ │ app-2   │
  │ web.1   │ │ web.2   │ │ web.1   │
  │ stdout  │ │ stdout  │ │ stdout  │
  └────┬────┘ └────┬────┘ └────┬────┘
       │           │           │
       ▼           ▼           ▼
  ┌──────────────────────────────────┐
  │       Log Collector              │
  │  (reads container stdout pipes)  │
  │                                  │
  │  Adds metadata:                  │
  │  - app name                      │
  │  - process type (web/worker)     │
  │  - instance ID (web.1)           │
  │  - timestamp (nanosecond)        │
  │  - deploy version (sha)          │
  └──────────────┬───────────────────┘
                 │
        ┌────────┼────────┐
        ▼        ▼        ▼
   ┌────────┐ ┌────────┐ ┌────────┐
   │ Ring   │ │ File   │ │ Stream │
   │ Buffer │ │ Store  │ │ to CLI │
   │(recent)│ │(rotate)│ │(SSE)   │
   └────────┘ └────────┘ └────────┘
```

**Log storage**:
- **In-memory ring buffer**: Last 1500 lines per app (for `forge logs` without `-f`)
- **File-based storage**: Rotated log files in `/var/forge/logs/<app>/` (7 day retention)
- **Real-time streaming**: Server-Sent Events (SSE) endpoint for `forge logs -f`

**Log format** (structured, one JSON object per line internally):
```json
{
  "ts": "2025-01-15T10:30:45.123456789Z",
  "app": "my-api",
  "proc": "web",
  "inst": "web.2",
  "ver": "abc1234",
  "stream": "stdout",
  "msg": "HTTP GET /api/users 200 12ms"
}
```

**Displayed to user** (colored, human-readable):
```
2025-01-15T10:30:45Z app[web.2]: HTTP GET /api/users 200 12ms
2025-01-15T10:30:46Z app[worker.1]: Processed job #4521 in 340ms
```

---

## Database Schema

PostgreSQL as the single source of truth for all Forge state.

```sql
-- ============================================================
-- USERS & AUTHENTICATION
-- ============================================================

CREATE TABLE users (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    email       TEXT NOT NULL UNIQUE,
    name        TEXT NOT NULL,
    api_key     TEXT NOT NULL UNIQUE,  -- forge CLI auth token
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_users_api_key ON users (api_key);

-- ============================================================
-- APPS
-- ============================================================

CREATE TABLE apps (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id    UUID NOT NULL REFERENCES users(id),
    name        TEXT NOT NULL UNIQUE,       -- subdomain: <name>.forge.example.com
    repo_path   TEXT NOT NULL,              -- /var/forge/repos/<name>.git
    status      TEXT NOT NULL DEFAULT 'created'
                CHECK (status IN ('created', 'running', 'stopped', 'errored')),

    -- Resource limits (per process instance)
    cpu_shares  INTEGER NOT NULL DEFAULT 512,    -- relative CPU weight
    memory_mb   INTEGER NOT NULL DEFAULT 512,    -- hard memory limit
    
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_apps_owner ON apps (owner_id);
CREATE INDEX idx_apps_name ON apps (name);

-- ============================================================
-- ENVIRONMENT VARIABLES (per app)
-- ============================================================

CREATE TABLE env_vars (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id      UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    key         TEXT NOT NULL,
    value       TEXT NOT NULL,              -- encrypted at rest
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (app_id, key)
);

CREATE INDEX idx_env_vars_app ON env_vars (app_id);

-- ============================================================
-- BUILDS
-- ============================================================

CREATE TABLE builds (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id          UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    source_sha      TEXT NOT NULL,          -- git commit SHA
    source_path     TEXT NOT NULL,          -- /var/forge/sources/<app>/<sha>.tar.gz
    status          TEXT NOT NULL DEFAULT 'queued'
                    CHECK (status IN ('queued', 'building', 'succeeded', 'failed')),
    image_ref       TEXT,                   -- OCI image reference when succeeded
    buildpack       TEXT,                   -- detected buildpack name
    build_log       TEXT,                   -- build output (stdout+stderr)
    started_at      TIMESTAMPTZ,
    finished_at     TIMESTAMPTZ,
    duration_ms     INTEGER,
    error_message   TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_builds_app ON builds (app_id);
CREATE INDEX idx_builds_status ON builds (status) WHERE status = 'queued';

-- ============================================================
-- RELEASES (immutable deploy records)
-- ============================================================

CREATE TABLE releases (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id      UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    version     INTEGER NOT NULL,           -- monotonically increasing per app
    build_id    UUID NOT NULL REFERENCES builds(id),
    status      TEXT NOT NULL DEFAULT 'pending'
                CHECK (status IN ('pending', 'deploying', 'active', 'rolled_back', 'failed')),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (app_id, version)
);

CREATE INDEX idx_releases_app_active ON releases (app_id) WHERE status = 'active';

-- ============================================================
-- PROCESSES (desired state: what should be running)
-- ============================================================

CREATE TABLE process_formation (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id      UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    type        TEXT NOT NULL,              -- 'web', 'worker', 'clock'
    quantity    INTEGER NOT NULL DEFAULT 1, -- desired instance count
    command     TEXT NOT NULL,              -- from Procfile or buildpack default
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (app_id, type)
);

-- ============================================================
-- CONTAINERS (actual state: what IS running)
-- ============================================================

CREATE TABLE containers (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id          UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    release_id      UUID NOT NULL REFERENCES releases(id),
    process_type    TEXT NOT NULL,           -- 'web', 'worker'
    instance_num    INTEGER NOT NULL,        -- 1, 2, 3...
    port            INTEGER NOT NULL UNIQUE, -- allocated from port pool
    pid             INTEGER,                 -- OS process ID of runc
    status          TEXT NOT NULL DEFAULT 'starting'
                    CHECK (status IN ('starting', 'running', 'stopping', 'stopped', 'crashed')),
    health_status   TEXT NOT NULL DEFAULT 'unknown'
                    CHECK (health_status IN ('unknown', 'healthy', 'unhealthy')),
    started_at      TIMESTAMPTZ,
    stopped_at      TIMESTAMPTZ,
    restart_count   INTEGER NOT NULL DEFAULT 0,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_containers_app ON containers (app_id);
CREATE INDEX idx_containers_status ON containers (status) WHERE status IN ('starting', 'running');
CREATE INDEX idx_containers_port ON containers (port);

-- ============================================================
-- DOMAINS (custom domain mappings)
-- ============================================================

CREATE TABLE domains (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id      UUID NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
    hostname    TEXT NOT NULL UNIQUE,       -- 'myapp.com' or 'api.myapp.com'
    tls_cert    TEXT,                       -- path to cert file (Let's Encrypt)
    verified    BOOLEAN NOT NULL DEFAULT false,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_domains_hostname ON domains (hostname);

-- ============================================================
-- DEPLOY LOG / AUDIT TRAIL
-- ============================================================

CREATE TABLE activity_log (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    app_id      UUID REFERENCES apps(id) ON DELETE SET NULL,
    user_id     UUID REFERENCES users(id) ON DELETE SET NULL,
    action      TEXT NOT NULL,             -- 'deploy', 'scale', 'config_change', 'rollback'
    details     JSONB,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_activity_log_app ON activity_log (app_id, created_at DESC);
```

**Key design decisions**:
- **Releases are immutable** — every deploy creates a new release. Rollback = create a new release pointing to an older build.
- **Desired vs actual state** — `process_formation` is desired ("I want 3 web processes"), `containers` is actual ("these 3 containers are running"). The Process Manager reconciles them.
- **Env vars encrypted at rest** — `value` column encrypted with AES-256-GCM, master key from environment variable.
- **Port allocation tracked in DB** — prevents port collisions across restarts.

---

## API Design

### Public API (for CLI and external integrations)

All endpoints require `Authorization: Bearer <api_key>` header.

#### Apps

```
POST   /api/v1/apps                     Create a new app
GET    /api/v1/apps                     List user's apps
GET    /api/v1/apps/:name               Get app details
DELETE /api/v1/apps/:name               Destroy app (stops containers, deletes repo)
PATCH  /api/v1/apps/:name               Update app settings (resource limits)
```

**Create app request**:
```json
POST /api/v1/apps
{
  "name": "my-api"
}
```

**Create app response**:
```json
{
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "name": "my-api",
  "status": "created",
  "git_url": "ssh://git@forge.example.com:2222/my-api.git",
  "web_url": "https://my-api.forge.example.com",
  "created_at": "2025-01-15T10:30:00Z"
}
```

#### Config (Environment Variables)

```
GET    /api/v1/apps/:name/config        List all env vars (values masked)
PUT    /api/v1/apps/:name/config        Bulk set env vars (triggers restart)
DELETE /api/v1/apps/:name/config/:key   Remove an env var (triggers restart)
```

**Set config request**:
```json
PUT /api/v1/apps/:name/config
{
  "DATABASE_URL": "postgres://...",
  "REDIS_URL": "redis://...",
  "SECRET_KEY": "abc123"
}
```

#### Builds

```
GET    /api/v1/apps/:name/builds        List builds (most recent first)
GET    /api/v1/apps/:name/builds/:id    Get build details + log
```

#### Releases

```
GET    /api/v1/apps/:name/releases      List releases
POST   /api/v1/apps/:name/releases/:version/rollback   Rollback to this version
```

#### Scaling

```
GET    /api/v1/apps/:name/formation     Get current formation
PATCH  /api/v1/apps/:name/formation     Update scaling
```

**Scale request**:
```json
PATCH /api/v1/apps/:name/formation
{
  "web": 3,
  "worker": 2
}
```

#### Logs

```
GET    /api/v1/apps/:name/logs?lines=100&source=web   Recent logs
GET    /api/v1/apps/:name/logs/stream                  SSE real-time stream
```

The SSE stream endpoint returns:
```
event: log
data: {"ts":"2025-01-15T10:30:45Z","proc":"web.2","msg":"GET /api/users 200 12ms"}

event: log
data: {"ts":"2025-01-15T10:30:46Z","proc":"worker.1","msg":"Processed job #4521"}
```

#### Domains

```
GET    /api/v1/apps/:name/domains       List custom domains
POST   /api/v1/apps/:name/domains       Add custom domain
DELETE /api/v1/apps/:name/domains/:id   Remove custom domain
```

### Internal API (server-to-server, localhost only)

```
POST   /internal/builds                 Triggered by git post-receive hook
POST   /internal/router/reload          Trigger route table rebuild
POST   /internal/health                 Container health check report
```

### API Error Format

```json
{
  "error": {
    "code": "app_not_found",
    "message": "App 'my-api' does not exist",
    "request_id": "req_abc123"
  }
}
```

### Rate Limiting

- 60 requests/minute per API key for mutating operations
- 300 requests/minute per API key for read operations
- Rate limit headers: `X-RateLimit-Limit`, `X-RateLimit-Remaining`, `X-RateLimit-Reset`

---

## CLI Design

### Installation & Auth

```bash
# Install
curl -fsSL https://forge.example.com/install.sh | sh

# Login (stores API key in ~/.forge/credentials)
forge login
# → Enter your API key: ****

# Or set via environment variable
export FORGE_API_KEY=fk_live_abc123
```

### Core Commands

```bash
# App lifecycle
forge create my-api                    # Create app + git remote
forge apps                             # List apps
forge info                             # Show app details (from current git repo)
forge destroy my-api                   # Delete app

# Deploy (just git push)
git push forge main

# Config
forge config                           # List env vars
forge config:set KEY=value KEY2=value  # Set env vars (triggers restart)
forge config:unset KEY                 # Remove env var

# Scale
forge ps                               # List running processes
forge scale web=3 worker=2             # Scale processes

# Logs
forge logs                             # Last 100 lines
forge logs -f                          # Stream real-time (tail -f)
forge logs -f --source=worker          # Stream only worker logs

# Releases
forge releases                         # List releases
forge rollback v5                      # Rollback to version 5

# Domains
forge domains                          # List domains
forge domains:add myapp.com            # Add custom domain
forge domains:remove myapp.com         # Remove custom domain
```

### CLI Implementation

```
forge CLI (Go binary)
├── cmd/
│   ├── create.go       # forge create
│   ├── apps.go         # forge apps
│   ├── config.go       # forge config, config:set, config:unset
│   ├── ps.go           # forge ps
│   ├── scale.go        # forge scale
│   ├── logs.go         # forge logs (HTTP + SSE streaming)
│   ├── releases.go     # forge releases, rollback
│   ├── domains.go      # forge domains
│   └── login.go        # forge login
├── api/
│   └── client.go       # HTTP client wrapper for Forge API
└── config/
    └── credentials.go  # Read/write ~/.forge/credentials
```

The CLI is a thin HTTP client. All logic lives in the server.

**CLI auto-detects the current app**: Reads the `forge` git remote from the current directory to determine which app commands apply to.

---

## Event / Message Flow

### Flow 1: `git push` → App Running

```
Developer                Git Server            API Server        Builder          Process Mgr       Router
    │                        │                     │                │                 │               │
    │── git push ──────────▶│                     │                │                 │               │
    │                        │                     │                │                 │               │
    │                        │── POST /internal/ ─▶│                │                 │               │
    │                        │   builds            │                │                 │               │
    │                        │                     │── enqueue ────▶│                 │               │
    │                        │                     │   build job    │                 │               │
    │                        │                     │                │                 │               │
    │◀─ "Build queued" ──────│                     │                │                 │               │
    │                        │                     │                │                 │               │
    │                        │                     │        ┌───────┴───────┐         │               │
    │                        │                     │        │ Detect lang   │         │               │
    │                        │                     │        │ Build image   │         │               │
    │                        │                     │        │ Push registry │         │               │
    │                        │                     │        └───────┬───────┘         │               │
    │                        │                     │                │                 │               │
    │                        │                     │◀─ build done ──│                 │               │
    │                        │                     │                                  │               │
    │                        │                     │── create release ──────────────▶│               │
    │                        │                     │                                  │               │
    │                        │                     │                          ┌───────┴───────┐       │
    │                        │                     │                          │ Pull image    │       │
    │                        │                     │                          │ Alloc port    │       │
    │                        │                     │                          │ Start runc    │       │
    │                        │                     │                          │ Health check  │       │
    │                        │                     │                          └───────┬───────┘       │
    │                        │                     │                                  │               │
    │                        │                     │                                  │── add route ─▶│
    │                        │                     │                                  │               │
    │                        │                     │                                  │── drain old ─▶│
    │                        │                     │                                  │   containers  │
    │                        │                     │                                  │               │
    │                        │                     │◀─ deploy complete ───────────────│               │
    │                        │                     │                                  │               │
```

### Flow 2: `forge scale web=3`

```
CLI              API Server         Process Manager         Router
 │                   │                    │                    │
 │── PATCH /formation─▶│                    │                    │
 │   {web: 3}        │                    │                    │
 │                   │── reconcile ──────▶│                    │
 │                   │   desired=3        │                    │
 │                   │   actual=1         │                    │
 │                   │                    │── start web.2 ───▶│
 │                   │                    │── start web.3 ───▶│ (add routes)
 │                   │                    │                    │
 │◀── 200 OK ────────│                    │                    │
```

### Flow 3: Container Crash + Auto-Restart

```
Container          Process Manager         Router
    │                    │                    │
    │── exits(1) ───────▶│                    │
    │                    │── remove route ──▶│
    │                    │                    │
    │                    │── check restart ──│
    │                    │   count < 5?      │
    │                    │   yes             │
    │                    │                    │
    │◀── restart ────────│                    │
    │                    │                    │
    │── healthy ────────▶│                    │
    │                    │── add route ─────▶│
```

---

## Folder Structure

```
forge/
├── cmd/
│   ├── forged/                  # Server daemon (API + all components)
│   │   └── main.go
│   └── forge/                   # CLI client
│       └── main.go
│
├── internal/
│   ├── api/                     # HTTP API server
│   │   ├── server.go            # Router setup, middleware
│   │   ├── apps.go              # App CRUD handlers
│   │   ├── builds.go            # Build handlers
│   │   ├── config.go            # Env var handlers
│   │   ├── formation.go         # Scaling handlers
│   │   ├── releases.go          # Release + rollback handlers
│   │   ├── logs.go              # Log streaming handlers (SSE)
│   │   ├── domains.go           # Custom domain handlers
│   │   ├── internal.go          # Internal-only endpoints
│   │   └── middleware/
│   │       ├── auth.go          # API key authentication
│   │       ├── ratelimit.go     # Rate limiting
│   │       └── requestid.go     # Request ID injection
│   │
│   ├── builder/                 # Build pipeline
│   │   ├── builder.go           # Build orchestrator
│   │   ├── detector.go          # Language detection
│   │   ├── buildpacks/
│   │   │   ├── golang.go        # Go buildpack
│   │   │   ├── python.go        # Python buildpack
│   │   │   ├── nodejs.go        # Node.js buildpack
│   │   │   ├── java.go          # Java buildpack
│   │   │   └── dockerfile.go    # Dockerfile fallback
│   │   ├── registry.go          # Local OCI image registry
│   │   └── procfile.go          # Procfile parser
│   │
│   ├── router/                  # Dynamic reverse proxy
│   │   ├── router.go            # HTTP reverse proxy
│   │   ├── routetable.go        # In-memory route table
│   │   ├── balancer.go          # Load balancing (round-robin, least-conn)
│   │   ├── drainer.go           # Connection draining for deploys
│   │   ├── tls.go               # TLS termination + ACME
│   │   └── websocket.go         # WebSocket proxy support
│   │
│   ├── process/                 # Process manager
│   │   ├── manager.go           # Container lifecycle orchestrator
│   │   ├── container.go         # Single container (start/stop/health)
│   │   ├── reconciler.go        # Desired vs actual state reconciliation
│   │   ├── healthcheck.go       # HTTP/TCP health checking
│   │   ├── portpool.go          # Port allocation
│   │   ├── cgroups.go           # cgroup v2 resource limits
│   │   └── deploy.go            # Rolling deploy orchestration
│   │
│   ├── logs/                    # Log aggregation
│   │   ├── collector.go         # Collect stdout/stderr from containers
│   │   ├── ringbuffer.go        # In-memory ring buffer (recent logs)
│   │   ├── filestore.go         # Rotated file storage
│   │   └── streamer.go          # SSE real-time streaming
│   │
│   ├── git/                     # Git server
│   │   ├── server.go            # SSH git server (receive packs)
│   │   ├── hooks.go             # Post-receive hook logic
│   │   └── repo.go              # Bare repo management
│   │
│   ├── domain/                  # Domain models
│   │   ├── app.go
│   │   ├── build.go
│   │   ├── release.go
│   │   ├── container.go
│   │   └── user.go
│   │
│   ├── store/                   # Database layer
│   │   ├── postgres.go          # Connection pool setup
│   │   ├── apps.go              # App queries
│   │   ├── builds.go            # Build queries
│   │   ├── releases.go          # Release queries
│   │   ├── containers.go        # Container state queries
│   │   ├── envvars.go           # Env var queries (encrypted)
│   │   └── migrations/
│   │       ├── 001_initial.sql
│   │       └── ...
│   │
│   └── crypto/                  # Encryption utilities
│       ├── encrypt.go           # AES-256-GCM for env var values
│       └── apikey.go            # API key generation + hashing
│
├── scripts/
│   ├── install.sh               # CLI installer (curl | sh)
│   └── post-receive.sh          # Git hook template
│
├── deployments/
│   ├── Dockerfile               # Forge server container image
│   ├── docker-compose.yml       # Local dev (Forge + Postgres)
│   └── systemd/
│       └── forged.service       # Systemd unit file for production
│
├── docs/
│   ├── ARCHITECTURE.md          # This file
│   ├── API.md                   # API reference
│   └── DEPLOYMENT.md            # How to install Forge on a VPS
│
├── go.mod
├── go.sum
├── Makefile
└── README.md
```

---

## MVP Roadmap

### Phase 1: Foundation (Week 1-2)

**Goal**: `forge create my-app && git push forge main` deploys a Go app.

- [ ] PostgreSQL schema + migrations
- [ ] API server skeleton (Echo or Chi router)
- [ ] App CRUD endpoints
- [ ] API key auth middleware
- [ ] Git bare repo creation on `forge create`
- [ ] Git SSH server (receive packs via `gliderlabs/ssh` or `go-git`)
- [ ] Post-receive hook → enqueue build
- [ ] Build worker: pull source tarball, detect Go, `go build`, create OCI image
- [ ] Local OCI image store (file-based, no registry server needed for MVP)
- [ ] Basic container start via `runc` (single instance, no scaling yet)
- [ ] Pass `$PORT` to app
- [ ] Static reverse proxy: route `app-name.localhost` → container port

**Demo at end of Phase 1**: `git push` a Go HTTP server, it builds and becomes reachable at `my-app.localhost:8080`.

### Phase 2: PaaS UX (Week 3-4)

**Goal**: Multi-app, scaling, logs, config, zero-downtime deploys.

- [ ] CLI tool: `forge create`, `forge apps`, `forge logs`, `forge config:set`
- [ ] Environment variable management (encrypted in DB, injected into containers)
- [ ] Procfile parsing (multiple process types)
- [ ] Scaling: `forge scale web=3` (Process Manager reconciler)
- [ ] Health checks (HTTP GET /health)
- [ ] Rolling deploys: start new → health check → drain old → kill old
- [ ] Log collector: capture container stdout → ring buffer → file
- [ ] Log streaming: `forge logs -f` via SSE
- [ ] Port pool allocation
- [ ] Dynamic route table: Router reloads when containers start/stop
- [ ] Basic cgroup limits (memory, CPU)

**Demo at end of Phase 2**: Full Heroku-like workflow — create, push, scale, config, logs, zero-downtime deploy.

### Phase 3: Production Polish (Week 5-6)

**Goal**: Reliable enough to run real apps.

- [ ] Python + Node.js buildpacks
- [ ] Rollback: `forge rollback v3`
- [ ] Custom domains + TLS (Let's Encrypt ACME)
- [ ] Container crash auto-restart (with backoff)
- [ ] Build log streaming (see build output in real-time during `git push`)
- [ ] Activity/audit log
- [ ] Rate limiting
- [ ] Request ID tracing (through proxy → app)
- [ ] Systemd service file for production deployment
- [ ] Install script (curl | sh for CLI)

### Phase 4: Advanced (Week 7-8, if time)

- [ ] Java buildpack
- [ ] Add-ons: `forge addons:create postgres` (provision a Postgres DB per app)
- [ ] Persistent volumes (for apps that need disk)
- [ ] WebSocket proxy support
- [ ] Metrics dashboard (requests/sec, response time, error rate per app)
- [ ] Multi-node support (deploy to multiple servers, simple scheduler)
- [ ] `forge run bash` — one-off process execution

---

## Infrastructure Plan

### Single-Server MVP (Week 1-6)

```
┌──────────────────────────────────────┐
│  VPS (4 CPU, 8 GB RAM, 80 GB SSD)   │
│                                      │
│  ┌─────────┐  ┌──────────────────┐   │
│  │ forged   │  │ PostgreSQL 16    │   │
│  │ (server) │  │ (state store)    │   │
│  └─────────┘  └──────────────────┘   │
│                                      │
│  ┌──────────────────────────────┐    │
│  │ User containers (runc)      │    │
│  │ [app1:web.1] [app1:web.2]  │    │
│  │ [app2:web.1] [app2:worker] │    │
│  └──────────────────────────────┘    │
│                                      │
│  /var/forge/                         │
│  ├── repos/       (bare git repos)   │
│  ├── sources/     (source tarballs)  │
│  ├── images/      (OCI images)       │
│  ├── containers/  (runc bundles)     │
│  └── logs/        (app log files)    │
└──────────────────────────────────────┘
```

**Recommended VPS**: Hetzner CX31 (4 vCPU, 8 GB, 80 GB) — ~$7/month. Enough for 10-20 small apps.

### Production (Phase 4+)

- Separate Postgres onto its own server or use managed DB
- Add a second server for container workloads
- Use SQLite for single-server, Postgres for multi-server
- Optional: NFS or object storage for source tarballs and images

---

## CI/CD Plan

### For Forge itself (developing the platform)

```yaml
# .github/workflows/ci.yml
name: CI
on: [push, pull_request]
jobs:
  test:
    runs-on: ubuntu-latest
    services:
      postgres:
        image: postgres:16
        env:
          POSTGRES_DB: forge_test
          POSTGRES_PASSWORD: test
        ports: ["5432:5432"]
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-go@v5
        with:
          go-version: "1.22"
      - run: go test ./... -race -count=1
      - run: go vet ./...

  lint:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: golangci/golangci-lint-action@v4

  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: go build -o forged ./cmd/forged
      - run: go build -o forge ./cmd/forge

  integration:
    runs-on: ubuntu-latest
    needs: [test, build]
    steps:
      - uses: actions/checkout@v4
      - run: |
          # Start Forge server
          # Push a sample Go app
          # Verify it builds and responds to HTTP
          ./scripts/integration-test.sh
```

### For apps deployed TO Forge

Forge is the CD target. CI runs elsewhere (GitHub Actions), then:
```bash
# In GitHub Actions:
git remote add forge ssh://git@forge.example.com:2222/my-api.git
git push forge main
```

---

## Observability Plan

### Metrics (Forge server itself)

Expose Prometheus metrics at `/metrics`:

```
# Build pipeline
forge_builds_total{status="succeeded|failed|queued"}
forge_build_duration_seconds{buildpack="go|python|nodejs"}

# Containers
forge_containers_running{app="my-api",process="web"}
forge_container_restarts_total{app="my-api"}
forge_container_oom_kills_total{app="my-api"}

# Router
forge_http_requests_total{app="my-api",status="2xx|4xx|5xx"}
forge_http_request_duration_seconds{app="my-api"}
forge_active_connections{app="my-api"}

# System
forge_port_pool_available
forge_disk_usage_bytes{type="images|sources|logs"}
```

### Logging

- Forge server logs: structured JSON to stdout (run under systemd, captured by journald)
- App logs: structured JSON per-container, aggregated by Log Collector

### Alerts (recommended for production Forge operators)

| Alert | Condition | Severity |
|-------|-----------|----------|
| Build queue backing up | `forge_builds_total{status="queued"} > 10` for 5m | Warning |
| Container OOM | `forge_container_oom_kills_total` increases | Critical |
| Router 5xx spike | `rate(forge_http_requests_total{status="5xx"}) > 0.05` | Critical |
| Disk space low | `forge_disk_usage_bytes > 80%` | Warning |
| Port pool exhausted | `forge_port_pool_available < 10` | Critical |

### Health Endpoint

```
GET /healthz
{
  "status": "ok",
  "postgres": "connected",
  "port_pool_available": 847,
  "containers_running": 12,
  "build_queue_depth": 0
}
```

---

## Security Plan

### Authentication

- **CLI ↔ API**: API keys (`fk_live_<random>`) in `Authorization: Bearer` header
- **Git push**: SSH key-based auth (user registers public key, Forge validates on push)
- **Internal API**: Localhost-only bind (127.0.0.1), no auth needed

### Container Isolation

- **Linux namespaces**: Each container gets its own PID, NET, MNT, UTS, IPC namespaces
- **cgroups v2**: Hard memory limits (OOM kill), CPU quotas, PID limits
- **Read-only rootfs**: Container filesystem is read-only except `/tmp` and app-specified writable paths
- **No privileged operations**: Containers run as non-root user (UID 1000)
- **Seccomp profile**: Restrict syscalls to a safe subset (no `mount`, `ptrace`, `reboot`, etc.)
- **No host network**: Containers have isolated network namespace, only exposed port is mapped

### Secrets Management

- Env var values encrypted at rest (AES-256-GCM)
- Master encryption key from environment variable (`FORGE_ENCRYPTION_KEY`)
- API keys stored as bcrypt hashes (only shown once on creation)
- No secrets in build logs (env vars injected at runtime, not build time)

### Network Security

- Router listens on 443 (HTTPS only, HTTP redirects to HTTPS)
- SSH git server on port 2222 (non-standard to reduce noise)
- Internal API on 127.0.0.1:9090 (not externally accessible)
- PostgreSQL on 127.0.0.1:5432 (not externally accessible)
- Containers cannot reach Forge internal services (iptables rules)

### Build Isolation

- Builds run in sandboxed containers with:
  - No access to host filesystem (except source tarball, read-only)
  - No access to Forge internal network
  - Limited outbound access (package registries only, via allowlist)
  - Timeout: 10 minutes max
  - Resource limits: 2 CPU, 2 GB RAM

---

## Trade-Off Analysis

### Build System: Buildpacks vs Dockerfiles

**Chose: Buildpacks first, Dockerfile fallback**

| Approach | Pros | Cons |
|----------|------|------|
| Buildpacks only | Simpler UX, no Dockerfile needed, consistent builds | Less flexible, must maintain buildpacks |
| Dockerfile only | Maximum flexibility, users control everything | Users must write Dockerfiles, inconsistent |
| Both (Forge approach) | Best of both worlds | More code to maintain |

*Trade-off*: Buildpacks reduce friction for 90% of apps. Dockerfile fallback handles the other 10%. Heroku, Railway, and Render all use this approach.

### Container Runtime: runc vs Docker

**Chose: runc directly**

| Approach | Pros | Cons |
|----------|------|------|
| Docker daemon | Easier to implement, mature tooling | Heavy dependency, daemon overhead, less educational |
| runc directly | Lightweight, educational, full control | More work, must handle image management yourself |
| containerd | Good middle ground, CRI support | Still a daemon, more complex than runc |

*Trade-off*: Using runc directly is harder but more impressive in a portfolio. It shows you understand containers at the OCI level, not just the Docker API. For an MVP, starting with Docker and migrating to runc later is also acceptable.

### Routing: Nginx vs Custom Go Proxy

**Chose: Custom Go reverse proxy**

| Approach | Pros | Cons |
|----------|------|------|
| Nginx + dynamic config | Battle-tested, high performance | Config reload is clunky, harder to integrate |
| Traefik / Caddy | Auto-discovery, ACME built-in | Heavy dependency, less educational |
| Custom Go proxy | Full control, tight integration, educational | Must handle edge cases (WebSocket, large bodies) |

*Trade-off*: Go's `net/http/httputil.ReverseProxy` is production-quality and gives us tight integration with the Process Manager. For raw performance under extreme load, Nginx wins — but Forge targets small-scale deployments where Go's proxy is more than sufficient.

### State Store: PostgreSQL vs SQLite

**Chose: PostgreSQL**

| Approach | Pros | Cons |
|----------|------|------|
| PostgreSQL | LISTEN/NOTIFY for Router updates, ACID, good tooling | Requires separate process, heavier |
| SQLite | Zero dependencies, embedded | No LISTEN/NOTIFY, file locking issues, less scalable |

*Trade-off*: PostgreSQL's LISTEN/NOTIFY is perfect for notifying the Router of route changes in real-time. SQLite is simpler but would require polling or a separate notification mechanism. For single-server MVP, SQLite is fine; for anything beyond, PostgreSQL is the right choice.

### Single Process vs Microservices

**Chose: Single binary (monolith)**

All components (API, Builder, Process Manager, Router, Log Collector) run in a single Go binary (`forged`). This is intentional:
- Single binary = simple deployment (one systemd service)
- Shared memory for route table (no network hops)
- Easier to develop and debug
- Forge is inherently single-server for MVP

Components communicate via Go channels and shared interfaces, not network calls. This makes it trivial to split into separate services later if multi-server support is needed.

---

## Demo Scenario

### The 60-Second Demo

```bash
# 1. Create an app (2 seconds)
$ forge create my-api
Creating app my-api... done
Git: ssh://git@forge.example.com:2222/my-api.git
Web: https://my-api.forge.example.com

# 2. Push code (30 seconds — build + deploy)
$ git push forge main
Counting objects: 42, done.
remote: Detecting language... Go (go.mod found)
remote: Building... go build -o /app/server ./cmd/server
remote: Build succeeded in 12s
remote: Deploying v1...
remote: Container web.1 started, waiting for health check...
remote: Health check passed
remote: v1 deployed successfully
remote: https://my-api.forge.example.com

# 3. It's live!
$ curl https://my-api.forge.example.com/health
{"status": "ok"}

# 4. Scale up (5 seconds)
$ forge scale web=3
Scaling web to 3... done

# 5. Set config (5 seconds)
$ forge config:set DATABASE_URL=postgres://... SECRET_KEY=abc123
Setting config... done (containers restarting)

# 6. Stream logs
$ forge logs -f
2025-01-15T10:30:45Z app[web.1]: HTTP GET /health 200 1ms
2025-01-15T10:30:46Z app[web.2]: HTTP GET /api/users 200 12ms
2025-01-15T10:30:47Z app[web.3]: HTTP POST /api/orders 201 45ms

# 7. Deploy a change (push again, zero-downtime)
$ git push forge main
remote: Building... succeeded in 8s
remote: Rolling deploy: starting new containers...
remote: Health checks passed, draining old containers...
remote: v2 deployed with zero downtime
```

### What to Show in Portfolio

1. **GIF/Video**: The 60-second demo above (terminal recording with `asciinema`)
2. **Architecture diagram**: The system architecture diagram from this doc
3. **Blog post**: "Building a PaaS from Scratch with Go" — walk through routing mesh + process manager
4. **Benchmark**: "Forge handles 5000 req/s through the reverse proxy on a $7 VPS"
5. **GitHub**: Clean repo with good README, CI passing, tagged releases

---

## Resume Bullet Points

**For Backend Engineer roles:**
> Designed and built Forge, a self-hosted PaaS in Go supporting git-push-to-deploy with automatic language detection, OCI container builds, and a dynamic reverse proxy routing mesh — handling 50+ concurrent applications with horizontal scaling and zero-downtime rolling deploys.

**For DevOps/Platform Engineer roles:**
> Built a Heroku-like internal developer platform from Linux primitives (namespaces, cgroups, runc), implementing a build pipeline, process manager with health-check-gated rolling deploys, real-time log aggregation, and automated TLS certificate provisioning — reducing deployment complexity from manual Docker workflows to a single `git push`.

**For SRE roles:**
> Engineered a PaaS with production reliability features: health-check-gated rolling deploys with automatic rollback, container crash detection with exponential backoff restart, cgroup-based resource isolation preventing noisy-neighbor effects, and Prometheus metrics for all platform operations.

---

## Interview Explanation

### "Tell me about a project you're proud of"

> "I built Forge, which is essentially a mini Heroku — a platform where you `git push` and your app is automatically built, deployed, and routed.
>
> The interesting technical challenges were:
>
> 1. **The build pipeline**: I wrote buildpacks that detect the language from the repo, compile the code, and produce OCI container images. Not Dockerfiles — the developer doesn't need to write anything except code and a Procfile.
>
> 2. **The routing mesh**: A Go reverse proxy that dynamically routes `app-name.forge.dev` to the right container. When you scale to 3 instances, it load-balances across all three. When you deploy a new version, it drains connections from old containers before killing them.
>
> 3. **Zero-downtime deploys**: New containers start, pass health checks, get added to the router, then old containers are drained and removed. If health checks fail, it automatically rolls back.
>
> 4. **Resource isolation**: Each app runs in its own Linux namespaces with cgroup limits, so one app can't consume all memory or CPU and take down other apps on the same server.
>
> The hardest part was the rolling deploy orchestration — coordinating the process manager, router, and health checker to transition traffic safely without dropping requests."

### Follow-Up Questions & Answers

**Q: Why not just use Kubernetes?**
> "Kubernetes is designed for large-scale orchestration across many nodes. Forge is designed for a single server running 10-50 small apps. The operational overhead of K8s is massive for that use case. Forge is a single Go binary with a Postgres database — you can set it up in 5 minutes."

**Q: How do you handle a build that takes too long?**
> "Builds have a 10-minute hard timeout. The build worker checks elapsed time and kills the build container if it exceeds the limit. The build is marked as failed and the user sees the timeout in their build log."

**Q: What happens if the Forge server itself crashes?**
> "Containers keep running — they're runc processes managed by the kernel, not child processes of Forge. When Forge restarts, the Process Manager reconciles: it reads desired state from Postgres, discovers running containers via the cgroup filesystem, and converges. Any containers that died during the outage get restarted."

**Q: How do you prevent a malicious app from attacking other apps?**
> "Multiple layers: Linux namespaces provide process and network isolation. Cgroup limits prevent resource exhaustion. Seccomp profiles restrict dangerous syscalls. Containers run as non-root. And iptables rules prevent containers from reaching Forge's internal services."

**Q: How does the log aggregation work?**
> "Each container's stdout/stderr is captured via a pipe that the Process Manager holds. A goroutine per container reads from the pipe, adds metadata (app name, process type, instance ID, timestamp), and fans into a central collector. The collector writes to an in-memory ring buffer for recent logs and rotated files for persistence. The CLI streams logs via Server-Sent Events."

---

## README Outline

```markdown
# Forge

A self-hosted PaaS. Push code, get a URL.

## Quick Start

\`\`\`bash
# Install Forge on a VPS
curl -fsSL https://get.forge.dev | sh

# Install the CLI
curl -fsSL https://get.forge.dev/cli | sh

# Create and deploy an app
forge create my-api
cd my-go-app
git remote add forge ssh://git@your-server:2222/my-api.git
git push forge main

# It's live
curl https://my-api.your-server.com
\`\`\`

## Features

- **Git push to deploy** — `git push forge main` builds and deploys
- **Automatic language detection** — Go, Python, Node.js, Java
- **Zero-downtime deploys** — rolling updates with health check gates
- **Horizontal scaling** — `forge scale web=3`
- **Real-time logs** — `forge logs -f`
- **Environment variables** — `forge config:set KEY=value`
- **Custom domains + TLS** — automatic Let's Encrypt certificates
- **Resource isolation** — cgroups prevent noisy neighbors
- **Rollbacks** — `forge rollback v3`

## How It Works

[Architecture diagram]

## Commands

| Command | Description |
|---------|-------------|
| `forge create <name>` | Create a new app |
| `forge apps` | List apps |
| `forge config:set K=V` | Set environment variables |
| `forge scale web=N` | Scale processes |
| `forge logs -f` | Stream real-time logs |
| `forge releases` | List deploy history |
| `forge rollback vN` | Rollback to version N |
| `forge domains:add` | Add custom domain |
| `forge destroy` | Delete an app |

## Deployment

### Requirements
- Linux (Ubuntu 22.04+ recommended)
- 2+ CPU cores, 4+ GB RAM
- PostgreSQL 15+
- Root access (for cgroups/namespaces)

### Install
\`\`\`bash
curl -fsSL https://get.forge.dev | sh
\`\`\`

## Development

\`\`\`bash
# Prerequisites
go 1.22+, PostgreSQL 16, runc

# Run locally
make dev

# Run tests
make test

# Build
make build
\`\`\`

## Architecture

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)

## License

MIT
```
