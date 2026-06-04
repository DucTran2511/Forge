# Product Overview

Forge is a self-hosted PaaS concept for developers who want Heroku-like
deployment ergonomics on their own Linux server.

The product promise is:

```text
Push code. Forge builds it, runs it, and gives it a URL.
```

## Problem

Solo developers and small teams often run several small services, APIs, demos,
and side projects. The common hosting options all have friction:

| Option | Strength | Pain |
|--------|----------|------|
| Managed PaaS | easy deployment | recurring cost and platform limits |
| Raw VPS | cheap and flexible | manual deploys, TLS, routing, logs, restarts |
| Kubernetes | powerful | too much operational overhead for small apps |

Forge targets the gap between raw VPS administration and managed PaaS products.

## Target User

Primary user:

- solo developer or small-team engineer
- owns a VPS
- deploys multiple small HTTP services
- wants a repeatable deployment workflow
- is comfortable with Linux but does not want to hand-maintain every app

Secondary users:

- platform/backend engineers building a portfolio systems project
- small internal teams that want a lightweight deployment target
- hobbyists running multiple side projects on one server

## Value Proposition

Forge should make a single server feel like a small deployment platform:

- app creation through a CLI
- Git push deployment
- automatic build and runtime setup
- hostname-based routing
- basic scaling
- logs from all app instances
- health checks and rollback
- resource limits to prevent one app from consuming the whole server

## Product Principles

- **Small-server first**: optimize for one VPS, not a cluster.
- **Clear mental model**: every major component should be explainable.
- **Useful before complete**: ship a narrow deploy loop before broad platform
  features.
- **Operator-owned workloads first**: MVP assumes trusted apps owned by the
  person running Forge.
- **No Kubernetes dependency**: Forge is intentionally not a Kubernetes wrapper.

## First User Journey

1. Install Forge on a Linux server.
2. Authenticate the CLI.
3. Create an app.
4. Add the Forge Git remote.
5. Push a Go HTTP service.
6. Watch build and deploy output.
7. Visit the generated URL.
8. Stream logs.
9. Deploy a code change.
10. Roll back if the new release fails.

## Differentiation

Forge is not trying to beat mature PaaS products on features. Its differentiation
is a focused combination:

- Heroku-style workflow
- single-server deployment
- direct use of Linux runtime primitives
- minimal dependency footprint
- strong educational and portfolio value

## Product Boundaries

Forge should not try to be everything at once.

In scope for MVP:

- one host
- one operator
- Go web apps
- Git push to deploy
- HTTP routing
- logs
- environment variables
- health checks
- rollback

Out of scope for MVP:

- billing
- team roles
- add-on marketplace
- databases per app
- persistent volumes
- multi-region deployment
- Kubernetes integration
- full Docker Compose compatibility
- fully untrusted multi-tenant hosting

## Product Risks

- The runtime scope can expand quickly if networking, isolation, and image
  handling are attempted all at once.
- A public README can overclaim if it describes planned features as finished.
- Supporting many languages too early will slow down the core deployment loop.
- Security language must match the actual implementation maturity.
- Build complexity is easy to underestimate. Even for Go-only support, real
  repositories introduce edge cases: private module dependencies, CGO-linked
  libraries, build tags, Go version mismatches between the build environment
  and `go.mod`, and non-standard project layouts. The build path should be
  validated against several real-world Go apps before declaring it reliable.

## Good Demo

The first credible demo should be small and real:

```text
forge create hello
git push forge main
curl http://hello.localhost:8080/health
forge logs -f hello
```

That proves the core value better than a long list of planned platform features.
