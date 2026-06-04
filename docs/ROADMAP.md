# Roadmap

This roadmap keeps Forge focused on a credible deploy loop before adding broad
PaaS features.

## Phase 0: Documentation and Design

Goal: define a clear product and technical scope.

Deliverables:

- product overview
- PRD
- architecture design
- staged roadmap
- explicit MVP non-goals

Completion check:

- README clearly says the current implementation status.
- planned features are not described as already shipped.
- MVP scope is small enough to build.

## Phase 1: Control Plane Skeleton

Goal: create the basic server, CLI, database schema, and app lifecycle.

See [PHASE_1.md](PHASE_1.md) for the deep implementation guide (Go codebase
organization, step-by-step plan, and completion checklist).

Deliverables:

- Go module and repository structure
- `forged` daemon skeleton
- `forge` CLI skeleton
- PostgreSQL migrations
- app create/list/info/destroy endpoints
- API key auth
- SSH key registration model
- basic tests for app lifecycle and auth

Completion check:

- `forge create hello` creates an app record.
- Forge creates the app repository path.
- `forge apps` lists created apps.
- tests run in CI.

Deferred:

- actual build execution
- runtime containers
- TLS
- scaling

## Phase 2: First Git Push Deploy

Goal: deploy one Go HTTP app from Git push to a reachable route.

Deliverables:

- Git receive server or bare-repo hook integration
- source archive storage
- build queue
- Go app detection
- Go build execution
- single `web` process formation
- runtime start on allocated port
- simple HTTP router
- recent log capture

Completion check:

- a minimal Go app can be pushed to Forge.
- Forge builds it.
- Forge starts one instance with `$PORT`.
- HTTP request reaches the app through the router.
- `forge logs` shows app output.

Note: at this phase, a new `git push` replaces the running instance without
health check gates or rollback protection. Redeploys may cause brief downtime.
This is acceptable for proving the core loop. Phase 3 adds deploy safety.

Deferred:

- multi-language support
- zero-downtime deploy
- custom domains
- strong container isolation

## Phase 3: Releases, Health, and Rollback

Goal: make deploys safe enough for repeated use.

Deliverables:

- immutable release records
- health checks
- deploy state machine
- failed deploy protection
- rollback command
- process restart with backoff
- daemon restart reconciliation
- build and deploy status output

Completion check:

- healthy release becomes active.
- failing release does not replace current active release.
- rollback restores a previous release.
- crashing app is restarted within configured limits.
- `forged` restart reconciles running app state.

Deferred:

- horizontal scaling
- custom TLS
- WebSockets

## Phase 4: Operational UX

Goal: add features expected from a small useful PaaS.

Deliverables:

- environment variable management
- encrypted env values
- log streaming with Server-Sent Events
- `forge ps`
- `forge releases`
- `forge config`
- better app status output
- request IDs through the router
- basic Prometheus metrics

Completion check:

- user can set config and redeploy/restart app.
- user can stream logs during requests.
- user can inspect active release and process status.
- metrics expose build, container, and router state.

Deferred:

- multi-user teams
- add-ons
- dashboard UI

## Phase 5: Scaling and Runtime Hardening

Goal: improve runtime safety and support multiple instances.

Deliverables:

- `forge scale web=N`
- load balancing across healthy instances
- connection draining
- cgroups v2 memory, CPU, and PID limits
- non-root runtime user
- read-only root filesystem
- network isolation design implementation
- firewall rules blocking Forge internals

Completion check:

- scaling up starts additional instances.
- scaling down drains and stops extra instances.
- one app cannot consume unlimited CPU, memory, or PIDs.
- app instances cannot directly reach PostgreSQL or internal APIs.

Deferred:

- multi-node scheduling
- fully untrusted public hosting

## Phase 6: Language and Domain Expansion

Goal: expand platform usefulness after the core loop is stable.

Deliverables:

- Python build support
- Node.js build support
- Dockerfile fallback
- custom domains
- ACME TLS automation
- WebSocket proxy support
- longer-term log retention

Completion check:

- at least one Python and one Node.js sample app deploy successfully.
- custom domain routes to an app.
- TLS certificate is issued and renewed in a test environment.

## Phase 7: Advanced Platform Features

These should wait until the core platform is proven.

Possible features:

- Java support
- persistent volumes
- one-off commands such as `forge run`
- add-on provisioning
- metrics dashboard
- team roles
- multi-node scheduling

## Execution Principles

- Each phase should produce a runnable demo or verifiable behavior.
- Do not add a language before the Go deploy loop is reliable.
- Do not advertise a feature in the README until it works.
- Prefer a small truthful demo over a large aspirational feature list.
- Keep architecture docs updated as implementation decisions change.
