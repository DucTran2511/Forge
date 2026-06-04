# Architecture Decision Records

This document records key technical decisions for Forge. Each decision captures
the context, choice, and consequences so future work can understand why the
system is shaped the way it is.

Format follows [Michael Nygard's ADR template](https://cognitect.com/blog/2011/11/15/documenting-architecture-decisions).

---

## ADR-001: Single Daemon Architecture

**Date**: 2026-06-01  
**Status**: Accepted

**Context**: Forge could be built as multiple processes (API server, build
worker, runtime manager, router) or as a single binary containing all
components.

**Decision**: Ship as a single Go binary (`forged`) with all components
running in-process, communicating through Go channels and shared interfaces.

**Consequences**:
- Deployment is simple: one binary, one systemd service.
- In-memory route table updates are instant (no network hops).
- Easier to develop, test, and debug as a solo developer.
- Cannot scale components independently — acceptable for a single-server
  target.
- Components can be split into separate processes later if needed, using
  PostgreSQL `LISTEN/NOTIFY` for coordination.

---

## ADR-002: PostgreSQL Over SQLite

**Date**: 2026-06-01  
**Status**: Accepted

**Context**: Forge needs a state store for apps, builds, releases, and
container state. SQLite would reduce dependencies. PostgreSQL adds an external
process but provides stronger concurrency and `LISTEN/NOTIFY`.

**Decision**: Use PostgreSQL as the single source of truth.

**Consequences**:
- `LISTEN/NOTIFY` enables real-time route table updates if components split.
- Concurrent build workers and API requests are safe without file-locking
  concerns.
- Partial unique indexes enforce invariants like "one active release per app"
  at the database level.
- Requires PostgreSQL to be installed and running on the server.
- Acceptable trade-off: PostgreSQL is a standard dependency for server
  software and is available on all Linux distributions.

---

## ADR-003: runc Instead of Docker Daemon

**Date**: 2026-06-01  
**Status**: Accepted

**Context**: App instances need process isolation. Docker provides a
high-level API but adds a daemon dependency and abstracts away the runtime
primitives that make Forge educational. `runc` is the OCI reference runtime
used by Docker and containerd under the hood.

**Decision**: Use `runc` directly for the hardened runtime target. The MVP
may start with plain OS processes and migrate to `runc` containers in a later
phase.

**Consequences**:
- Forge must handle image unpacking, bundle creation, cgroup setup, network
  configuration, and log capture that Docker would otherwise provide.
- This is more work but produces a more educational and impressive project.
- No Docker daemon dependency at runtime.
- The MVP can start simpler (plain processes with `$PORT`) and adopt `runc`
  when isolation becomes a priority.

---

## ADR-004: Custom Go Reverse Proxy Over Nginx/Caddy

**Date**: 2026-06-01  
**Status**: Accepted

**Context**: Forge needs a reverse proxy to route traffic by hostname. Nginx
and Caddy are mature options. A custom Go proxy integrates directly with
runtime state.

**Decision**: Build the router as a Go `net/http/httputil.ReverseProxy` with
a custom director function.

**Consequences**:
- Tight integration: the router reads the route table from shared memory and
  reacts to container state changes instantly.
- Connection draining during deploys is controlled directly by the process
  manager.
- Not as battle-tested as Nginx under extreme load — acceptable for the
  single-server, small-app target.
- Go's HTTP stack handles most edge cases (large bodies, chunked encoding,
  timeouts) but WebSocket support requires explicit handling.

---

## ADR-005: API Key Hash Storage

**Date**: 2026-06-01  
**Status**: Accepted

**Context**: The CLI authenticates to the API server using API keys. Keys
could be stored in plain text or as hashes.

**Decision**: Store API keys as bcrypt hashes. The raw key is shown to the
user exactly once on creation.

**Consequences**:
- A database compromise does not expose usable API keys.
- Key lookup requires hashing the incoming key and comparing — bcrypt is
  intentionally slow. For a single-server PaaS with low request volume, this
  is acceptable.
- If performance becomes an issue, switch to HMAC-SHA256 with a server-side
  secret, which allows constant-time comparison without bcrypt cost.

---

## Template for New Decisions

```
## ADR-NNN: Title

**Date**: YYYY-MM-DD
**Status**: Proposed | Accepted | Deprecated | Superseded by ADR-NNN

**Context**: What is the issue?

**Decision**: What was decided?

**Consequences**: What are the results?
```
