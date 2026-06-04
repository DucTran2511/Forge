# Product Requirements Document

## Status

Draft PRD for the Forge MVP. This document defines what must be true before the
project can claim to have a working first version.

## Objective

Build a self-hosted deployment platform that lets a developer deploy a Go HTTP
application to a single Linux server with one Git push.

## MVP Statement

Forge MVP is complete when a user can:

1. create an app
2. push a Go service to Forge over Git
3. have Forge build and start the service
4. reach the service through the Forge router
5. view logs
6. deploy a new release
7. roll back to the previous healthy release

## Goals

- Reduce deployment of a small Go HTTP app to a CLI command plus `git push`.
- Keep the architecture understandable and operable by one developer.
- Provide enough runtime management to survive process crashes and bad deploys.
- Produce clear logs and status output for debugging failed builds or deploys.

## Non-Goals

- Multi-node scheduling.
- Running hostile third-party workloads.
- Full buildpack ecosystem support.
- Managed databases or add-ons.
- Team permissions.
- Billing.
- Production-grade TLS automation in the first milestone.

## Personas

### Solo Developer

Needs a cheap and repeatable way to deploy side projects and APIs on a VPS.

Success means:

- setup is understandable
- app deploys are repeatable
- logs are easy to inspect
- a failed deploy does not destroy the last working version

### Portfolio Backend Engineer

Needs a project that demonstrates practical systems knowledge.

Success means:

- architecture is explainable
- implementation proves real runtime control
- tradeoffs are documented honestly
- demo is reproducible

## Functional Requirements

### P0: App Lifecycle

- User can create an app by name.
- Forge creates the backing Git repository.
- Forge returns the Git remote URL and default app URL.
- User can list apps.
- User can inspect app status.
- User can destroy an app and stop its running processes.

Acceptance criteria:

- `forge create hello` creates exactly one app record.
- app names are validated before creation.
- destroying an app stops its instances and removes route entries.

### P0: Git Push Deployment

- Forge accepts Git pushes over SSH.
- Forge authenticates the pushing user by SSH key.
- A push to the main branch creates a build job.
- Build output is visible to the user.

Acceptance criteria:

- pushing a valid Go app creates a build row.
- pushing to an unknown app fails with a clear message.
- a failed build does not affect the currently running release.

### P0: Go Build Support

- Forge detects Go apps through `go.mod`.
- Forge builds a runnable server binary.
- Forge supports a `Procfile` command for the `web` process.
- Forge injects `$PORT` at runtime.

Acceptance criteria:

- a minimal Go HTTP app builds successfully.
- missing `go.mod` returns a clear unsupported-app error.
- build timeout produces a failed build with logs.

### P0: Runtime Management

- Forge starts one `web` instance for the active release.
- Forge records process ID, port, release, and status.
- Forge detects process exit.
- Forge restarts crashed processes with bounded backoff.

Acceptance criteria:

- a deployed app remains reachable after `forged` restarts and reconciles state.
- a crashed app is restarted up to the configured limit.
- a stopped app is not routed.

### P0: Routing

- Forge routes requests by hostname to the active healthy app instance.
- Forge only routes to running and healthy instances.
- Forge returns a clear error for unknown hostnames.

Acceptance criteria:

- `hello.localhost` or an equivalent configured host reaches the app.
- unknown apps return 404 or a platform error page.
- a failed deploy does not route traffic to the failed release.

### P0: Logs

- Forge captures stdout and stderr from app instances.
- User can fetch recent logs.
- User can follow logs in real time.

Acceptance criteria:

- `forge logs hello` shows recent output.
- `forge logs -f hello` streams new output.
- logs include app, process type, instance number, and timestamp.

### P1: Environment Variables

- User can set and unset environment variables.
- Values are encrypted at rest.
- Config changes restart affected app instances.

Acceptance criteria:

- `forge config:set KEY=value` updates runtime environment.
- config values are masked when listed.
- secrets do not appear in build logs.

### P1: Releases and Rollback

- Each successful deploy creates an immutable release.
- User can list releases.
- User can roll back to the previous release.

Acceptance criteria:

- rollback starts the previous release and updates routing.
- failed rollback leaves the current release active.
- release history remains queryable.

### P1: Health Checks

- Forge supports HTTP health checks.
- New releases must pass health checks before receiving traffic.
- Unhealthy instances are removed from routing.

Acceptance criteria:

- app with passing `/health` becomes active.
- app with failing `/health` does not replace the current release.
- health check failures are visible in app status.

### P2: Scaling

- User can set the number of `web` instances.
- Router load-balances across healthy instances.
- Scaling down drains in-flight requests before stopping instances.

Acceptance criteria:

- `forge scale web=3` starts three instances.
- `forge ps` shows all instances and statuses.
- scaling down waits up to 30 seconds for in-flight requests to drain
  before force-stopping extra instances.
- scaling to zero stops all instances and removes routes.

## Nonfunctional Requirements

### Reliability

- A failed build must not affect the active release.
- A failed deploy must not route traffic to the new release.
- `forged` restart should reconcile desired and actual runtime state.

### Security

- API keys are stored as hashes.
- SSH keys are registered and validated.
- environment values are encrypted at rest.
- internal services are not exposed publicly.
- hardened runtime isolation is required before hosting untrusted apps.

### Operability

- every build and deploy has a visible status.
- app logs are accessible through the CLI.
- platform logs are structured.
- health endpoint reports database and runtime status.

### Performance

MVP performance targets are modest:

- create app in under 2 seconds
- route simple HTTP requests with low overhead on a VPS
- build a minimal Go app in under 30 seconds after source upload
- stream logs within 1 second of app output

## Success Metrics

MVP success:

- one documented demo app deploys from a fresh checkout
- failed build leaves old app running
- failed health check leaves old app running
- logs and status output make failures understandable

The MVP is done when this sequence works end-to-end:

```bash
forge create hello
cd sample-go-app && git push forge main   # builds and deploys
curl http://hello.localhost:8080/health    # 200 OK
forge logs hello                           # shows the request

# push a bad release
git push forge main                        # builds ok, health check fails
curl http://hello.localhost:8080/health    # still 200 (old release kept)
forge releases                             # shows v1 active, v2 failed
forge rollback v1                          # explicit rollback works
```

Project quality metrics:

- tests cover app creation, build state transitions, release activation, and
  routing decisions
- architecture docs match the implemented behavior
- README does not advertise unavailable commands as working

## Open Product Questions

Decision principle: when in doubt, choose the simpler option that works for a
single-operator MVP. Revisit when the simpler choice becomes a proven
limitation.

- Should the first public demo use `localhost` routing or require a real domain?
- Should TLS wait until custom domains are implemented?
- Should the first build path use direct OCI assembly or a temporary helper such
  as Buildah?
- Should app names be globally unique or scoped to a user?
- What is the minimum acceptable isolation level for a public alpha?
