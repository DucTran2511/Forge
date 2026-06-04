# Phase 1: Control Plane Skeleton — Deep Implementation Guide

This document is the detailed build guide for **Phase 1** of Forge, as defined in
[ROADMAP.md](ROADMAP.md). It is written for someone who has **never built a Go
project before** and is coming from a **functional programming** background. It
explains what Phase 1 is, how to organize a Go codebase, the Go concepts you
need, and a concrete step-by-step plan with completion checks.

> Read [ROADMAP.md](ROADMAP.md), [PRD.md](PRD.md), and [ARCHITECTURE.md](ARCHITECTURE.md)
> first. This doc assumes the target shapes defined there (data model, API
> sketch, CLI sketch).

---

## 1. What Phase 1 actually is

Phase 0 (done) produced the docs. Phase 1 builds the **control plane skeleton**:
the smallest real program that can *track apps in a database* through a server
and a CLI. It deliberately does **not** build code, run containers, route
traffic, or do TLS — those are Phase 2+.

Think of Phase 1 as building the **"nouns and bookkeeping"** of Forge:

- a daemon (`forged`) that runs an HTTP API
- a CLI (`forge`) that calls that API
- a PostgreSQL database with migrations
- the ability to **create / list / inspect / destroy an app record**
- API-key authentication
- a model for registering SSH keys (stored, not yet used for pushes)
- tests + CI

The verbs that *do real work* (build, deploy, route, log) come later. Phase 1 is
the foundation everything else hangs off.

### Phase 1 deliverables (from the roadmap)

- [ ] Go module and repository structure
- [ ] `forged` daemon skeleton (HTTP server, config, graceful shutdown)
- [ ] `forge` CLI skeleton (Cobra commands talking to the API)
- [ ] PostgreSQL migrations (at minimum `users`, `ssh_keys`, `apps`)
- [ ] App `create` / `list` / `info` / `destroy` endpoints
- [ ] API-key authentication middleware
- [ ] SSH key registration model + endpoint
- [ ] Tests for app lifecycle and auth

### Phase 1 "done" looks like

These are the roadmap's completion checks, made concrete:

1. `forge create hello` → returns 201, inserts exactly one row in `apps`, and
   prints the Git remote URL + default app URL.
2. Forge creates the app's repository **path** on disk (e.g.
   `/var/forge/repos/hello.git` — directory only; a real bare repo + push is
   Phase 2).
3. `forge apps` lists created apps from the database.
4. `forge info hello` shows the app's status/metadata; `forge destroy hello`
   deletes the record (and the empty repo path).
5. Every request needs a valid API key; an invalid/missing key returns 401.
6. `go test ./...` passes locally **and in CI** (GitHub Actions).

### Explicitly deferred to later phases

Don't build these in Phase 1, even if tempting: actual `git push` receive,
build execution, runtime containers, the reverse-proxy router, log capture,
health checks, env-var encryption, TLS, scaling. Phase 1 only needs the **DB
tables and code structure** to exist where later phases will plug in.

---

## 2. How to organize a Go codebase

This is the part most new-to-Go developers get wrong, so it gets the most
detail. Go has strong community conventions; following them makes your project
instantly readable to other Go developers.

### 2.1 The big idea: a **package** is the unit of organization

In Go, the unit you reason about is the **package** (a directory of `.go` files
that share a name), not the class or the file. A few rules that surprise newcomers:

- **One directory = one package.** All `.go` files in a directory must declare
  the same `package foo`. You cannot have two packages in one directory.
- **Files are cosmetic.** Splitting a package across `app.go`, `app_store.go`,
  `app_handlers.go` is purely for human readability — the compiler treats them
  as one unit. There are no per-file imports-visible-only-here rules.
- **Visibility is by capitalization, not keywords.** An identifier starting with
  an **uppercase** letter (`CreateApp`) is *exported* (public to other packages).
  Lowercase (`createApp`) is package-private. There is no `public`/`private`
  keyword.
- **No circular imports.** Package A importing B importing A is a compile error.
  This forces a clean dependency direction and is a feature, not a bug — design
  your packages as a DAG.

### 2.2 The standard project layout

This is the widely used layout (popularized by the
[golang-standards/project-layout](https://github.com/golang-standards/project-layout)
repo). Here is a concrete proposal for Forge Phase 1:

```text
forge/
  go.mod                      # module definition (the project's identity)
  go.sum                      # dependency checksums (committed, like a lockfile)
  Makefile                    # build/test/lint shortcuts
  README.md
  docs/

  cmd/                        # entrypoints — one subdir per binary
    forged/
      main.go                 # the daemon: wires everything up, starts server
    forge/
      main.go                 # the CLI: sets up Cobra, runs

  internal/                   # private code — cannot be imported by other repos
    config/
      config.go               # load config from env/flags
    server/
      server.go               # HTTP server setup, routing, middleware wiring
      middleware.go           # auth, request ID, logging middleware
      errors.go               # the standard error response shape
    api/
      apps.go                 # HTTP handlers for /api/v1/apps
      sshkeys.go              # HTTP handlers for /api/v1/ssh-keys
    app/                      # the "app" domain: business logic
      app.go                  # App struct + lifecycle rules (validate name, etc.)
      service.go              # CreateApp/ListApps/DestroyApp orchestration
    store/                    # database access layer
      store.go                # DB connection + interface
      apps.go                 # SQL for apps table
      users.go                # SQL for users table
      sshkeys.go              # SQL for ssh_keys table
    auth/
      apikey.go               # API key generation, hashing, verification

  migrations/                 # SQL migration files (0001_init.up.sql, ...)

  pkg/                        # (optional) library code safe for others to import
                              # Phase 1 probably needs none — prefer internal/.
```

Key conventions explained:

- **`cmd/<binary>/main.go`** — every executable lives under `cmd/`. The `main.go`
  file should be *thin*: parse config, construct dependencies, start the server,
  handle shutdown. No business logic here. Each `cmd` subdir compiles to one
  binary whose name is the directory name (`forged`, `forge`).
- **`internal/`** — Go enforces a special rule: code under `internal/` can only
  be imported by code rooted at the same parent. This means nobody outside Forge
  can import your guts — perfect for application code. **Put almost everything
  here.**
- **`pkg/`** — only for code you intend to be a reusable public library. For an
  application like Forge you likely don't need it; don't cargo-cult it.
- **`migrations/`** — plain `.sql` files managed by a migration tool (see §5.3).

### 2.3 How to slice packages (the FP analogy)

Coming from FP, you might want to organize by "type of thing" (all types here,
all functions there). **Don't.** Go organizes by **domain/feature**, and each
package bundles its data types *with* the functions that operate on them.

Mental mapping from FP to Go packages:

| FP concept | Go equivalent |
|---|---|
| A module exporting types + functions | A **package** |
| A record / product type | A **struct** |
| A sum type / tagged union | usually an **interface** + concrete types, or a string/int enum with constants |
| A typeclass / trait | an **interface** (defined by method set) |
| A pure function | a plain **function** (`func DoThing(x T) (R, error)`) |
| A function with effects (IO) | a **method on a struct** that holds the dependency (e.g. a DB handle) |
| Currying / partial application | a struct holding the "captured" deps, with methods (a "service" struct) |

The dependency direction for Forge should flow **inward**:

```text
cmd/forged  ->  internal/server  ->  internal/api  ->  internal/app  ->  internal/store  ->  database
                                                   \->  internal/auth
```

- `store` knows about SQL, not HTTP.
- `app` knows business rules (valid name, default domain), not SQL strings or
  HTTP status codes — it calls `store` through an **interface**.
- `api` translates HTTP <-> `app` calls and never writes SQL.
- `cmd/forged/main.go` wires the concrete pieces together.

This separation is what lets you unit-test `app` logic without a database (by
passing a fake store), which directly satisfies the "tests for app lifecycle and
auth" deliverable.

---

## 3. Go for a functional programmer: the mental shifts

You already think in types and functions, which is most of the battle. Here are
the specific places Go will feel different, with the minimum you need for Phase 1.

### 3.1 Errors are values, not exceptions

There are **no exceptions** in idiomatic Go. Functions that can fail return an
`error` as their **last return value**, and you check it explicitly:

```go
app, err := store.CreateApp(ctx, name)
if err != nil {
    return nil, fmt.Errorf("create app %q: %w", name, err)
}
// use app
```

- This is essentially `Result[T, E]` / `Either`, but **unwrapped manually** with
  an `if err != nil` check after every fallible call. It's verbose; embrace it.
- `%w` wraps an error so callers can inspect the chain with `errors.Is` /
  `errors.As` (analogous to matching on an error variant).
- `panic` exists but is for *programmer bugs / unrecoverable states*, not control
  flow. Don't use it for expected failures like "app not found".

### 3.2 Structs and methods instead of objects

```go
type App struct {
    ID            string
    Name          string
    RepoPath      string
    DefaultDomain string
    Status        string
}

// A method: `s` is the receiver (like `self`). Pointer receiver `*Service`
// lets the method use the struct's fields/deps.
func (s *Service) CreateApp(ctx context.Context, name string) (*App, error) {
    if !validName(name) {
        return nil, ErrInvalidName
    }
    return s.store.InsertApp(ctx, name)
}
```

- A **method set** on a type is how a type satisfies an interface (next point).
- **Pointer vs value receivers**: use a pointer receiver (`*Service`) when the
  method mutates the struct or the struct is large or holds shared deps (like a
  DB handle). Use value receivers for small immutable value types. When in doubt
  for your "service" types, use pointers consistently.

### 3.3 Interfaces are structural (duck typing), defined by the consumer

This is the most important Go idiom and the closest thing to a typeclass:

```go
// Defined in package `app` — the CONSUMER declares what it needs.
type Store interface {
    InsertApp(ctx context.Context, name string) (*App, error)
    ListApps(ctx context.Context) ([]*App, error)
    DeleteApp(ctx context.Context, name string) error
}
```

- A type satisfies this interface **automatically** if it has those methods — no
  `implements` keyword, no explicit declaration. This is *structural* typing.
- **Define interfaces where they are used (the consumer), not where the concrete
  type lives.** So `app.Store` is declared in the `app` package, and your real
  `store.Postgres` happens to satisfy it. This lets you pass a fake in tests.
- Keep interfaces **small** ("the bigger the interface, the weaker the
  abstraction"). One- to three-method interfaces are normal.

### 3.4 `context.Context` is threaded everywhere

Almost every function that does IO takes `ctx context.Context` as its **first
parameter**. It carries cancellation/deadline signals (e.g. the HTTP request was
canceled) and request-scoped values. Just thread it through; you'll wire it from
the HTTP request down to the DB query.

### 3.5 Zero values, slices, maps, and `nil`

- Every type has a **zero value** (0, `""`, `false`, `nil` for pointers/slices/
  maps/interfaces). A freshly declared `var x int` is `0`, not undefined.
- **Slices** `[]T` are growable arrays (`append(s, v)`); **maps** `map[K]V` are
  hash maps. A `nil` slice is safe to `append` to and `range` over; a `nil` map
  is safe to read but **panics on write**, so initialize with `make(map[K]V)`.
- There are no generics-heavy `Option` types in std Go for this; "no value" is
  usually a `nil` pointer or a zero value plus an `ok bool`.

### 3.6 Concurrency exists but you barely need it in Phase 1

Goroutines (`go f()`) and channels are Go's famous feature, but Phase 1's HTTP
server already runs each request in its own goroutine for you. You don't need to
write concurrent code yourself yet — defer learning channels until Phase 2's
build queue.

### 3.7 Formatting and tooling are non-negotiable

- `gofmt` / `go fmt` auto-formats code; there is exactly **one** correct format.
  Configure your editor to run it on save. Don't argue about style.
- `go vet` catches suspicious code; `staticcheck` / `golangci-lint` catch more.
- These should run in CI (see §6).

---

## 4. The libraries you'll use in Phase 1

The architecture doc already commits to these; here's why and how they fit.

| Need | Choice | Notes |
|---|---|---|
| CLI framework | [`spf13/cobra`](https://github.com/spf13/cobra) | Commands like `forge create`, `forge apps`. Each command is a `*cobra.Command`. |
| HTTP router | [`go-chi/chi`](https://github.com/go-chi/chi) | Lightweight router + middleware on top of std `net/http`. |
| PostgreSQL driver | [`jackc/pgx`](https://github.com/jackc/pgx) | Modern Postgres driver; use `pgxpool` for a connection pool. |
| Migrations | [`golang-migrate/migrate`](https://github.com/golang-migrate/migrate) or [`pressly/goose`](https://github.com/pressly/goose) | Plain SQL up/down files. Pick one and stick with it. |
| Password/key hashing | `golang.org/x/crypto/bcrypt` | For API key hashing (ADR-005). |
| Config | env vars + flags (std lib `os` / `flag`), optionally `kelseyhightower/envconfig` | Keep it simple. |

You do **not** need a heavyweight web framework or an ORM. Idiomatic Go for this
project is "router + driver + hand-written SQL". An ORM would fight the
hand-tuned schema/indexes in ARCHITECTURE.md.

---

## 5. Step-by-step Phase 1 plan

Build in this order. Each step ends in something runnable/testable, matching the
roadmap principle "each phase produces a verifiable behavior."

### Step 0 — Install Go and verify

- Install the current Go release (1.22+). Verify with `go version`.
- Editor: VS Code + the official Go extension, or GoLand. Enable format-on-save.

### Step 1 — Initialize the module and skeleton

```bash
go mod init github.com/DucTran2511/Forge   # module path = repo URL
mkdir -p cmd/forged cmd/forge internal migrations
```

- `go.mod` is your project identity + dependency list; `go.sum` is the checksum
  lockfile. **Commit both.**
- Add a minimal `cmd/forged/main.go` that starts an HTTP server returning 200 on
  `/healthz`, and a `cmd/forge/main.go` that prints a version string via Cobra.
- Verify: `go run ./cmd/forged` serves `GET /healthz`; `go run ./cmd/forge --help`
  prints usage.

### Step 2 — Config + graceful shutdown for `forged`

- `internal/config`: read `FORGE_DATABASE_URL`, `FORGE_LISTEN_ADDR`,
  `FORGE_DATA_DIR` (defaults to `/var/forge`) from env, with sane defaults.
- In `main.go`, start `http.Server` in a goroutine and shut it down cleanly on
  `SIGINT`/`SIGTERM` using `signal.NotifyContext` + `server.Shutdown(ctx)`.
- Verify: Ctrl-C stops the server without dropping in-flight requests.

### Step 3 — Database connection + migrations

- Run Postgres locally (Docker: `postgres:16`, or the provided dev setup).
- Write `migrations/0001_init.up.sql` containing the `users`, `ssh_keys`, and
  `apps` tables from [ARCHITECTURE.md §Data Model](ARCHITECTURE.md). (You can add
  the later tables now or defer them — at minimum these three for Phase 1.)
  Provide a matching `.down.sql`.
- `internal/store`: open a `pgxpool.Pool` from the config URL; add a `Ping` used
  by `/healthz` (make health reflect DB reachability).
- Verify: migrations apply cleanly up and down; `forged` reports healthy only
  when the DB is reachable.

### Step 4 — Users + API keys (auth)

- `internal/auth`: generate a random API key (e.g. 32 bytes, base64url),
  bcrypt-hash it, store the hash on the `users` row; return the raw key **once**.
- For Phase 1 you can seed a single operator user via a `forged` admin subcommand
  or a migration/bootstrap step (e.g. `forged create-user --email ...` prints the
  key once).
- `internal/server/middleware.go`: an auth middleware that reads
  `Authorization: Bearer <key>`, looks up the user by comparing the bcrypt hash,
  and rejects with `401` + the standard error JSON on failure.
- Verify (test): request without/with bad key → 401; with good key → handler runs.

### Step 5 — App domain + store

- `internal/app`: `App` struct, `validName` (lowercase, dns-safe, length limits),
  default domain derivation (`<name>.localhost` for dev), and a `Service` with
  `CreateApp`, `ListApps`, `GetApp`, `DestroyApp`. Define the `Store` interface
  **here**.
- `internal/store/apps.go`: implement those methods with real SQL using `pgx`.
  Enforce uniqueness via the DB constraints (catch the unique-violation error and
  translate it to a friendly `ErrAppExists`).
- On create, also create the repo path directory under
  `<data_dir>/repos/<name>.git` (directory only in Phase 1).
- On destroy, delete the row and remove the (empty) repo path.
- Verify (test): create→list shows it; duplicate create→`ErrAppExists`; destroy
  removes it. Test `Service` with a **fake `Store`** (no DB) for pure logic, plus
  one integration test against a real test DB.

### Step 6 — HTTP API handlers

- `internal/api/apps.go`: wire the endpoints from the API sketch:
  - `POST /api/v1/apps` (body `{"name": "..."}`) → 201 + app JSON
  - `GET /api/v1/apps` → 200 + array
  - `GET /api/v1/apps/:name` → 200 or 404
  - `DELETE /api/v1/apps/:name` → 204 or 404
- `internal/api/sshkeys.go`: `POST`/`GET`/`DELETE` for registering SSH public
  keys (store fingerprint + key; not used for pushes yet).
- Use the standard error envelope (`{"error": {"code", "message", "request_id"}}`)
  and a request-ID middleware so logs and errors correlate.
- Verify (test): table-driven handler tests using `httptest.NewServer` /
  `httptest.NewRecorder`.

### Step 7 — CLI commands

- `internal/` client or inline in `cmd/forge`: a thin HTTP client that reads the
  API base URL + key from `~/.forge/config` (write it via `forge login`).
- Cobra commands mapping to the API: `forge create <name>`, `forge apps`,
  `forge info <name>`, `forge destroy <name>`. Keep the CLI dumb — validation and
  logic live server-side (per ARCHITECTURE.md).
- Verify: the completion-check commands work end to end against a running `forged`.

### Step 8 — Tests + CI

- `go test ./...` should cover: name validation, `Service` lifecycle (fake store),
  auth middleware, and at least one DB-backed integration test.
- Add a GitHub Actions workflow (see §6) running fmt-check, vet, lint, and tests
  with a Postgres service container.
- Verify: CI is green on a PR.

---

## 6. Testing and CI in Go

### Testing

- Tests live **next to the code**, in files ending `_test.go`, usually in the
  same package. A test is `func TestXxx(t *testing.T)`.
- Idiomatic Go uses **table-driven tests**: a slice of `{name, input, want}`
  structs looped with `t.Run(tc.name, func(t *testing.T){ ... })`.
- Standard library is enough; many use [`testify`](https://github.com/stretchr/testify)
  for `assert`/`require` ergonomics. Either is fine — be consistent.
- For HTTP: `net/http/httptest`. For DB: spin a real Postgres in CI (cheap and
  realistic) rather than mocking SQL.
- Run all tests: `go test ./...`. With race detector: `go test -race ./...`.

### CI (GitHub Actions sketch)

```yaml
# .github/workflows/ci.yml
name: ci
on: [push, pull_request]
jobs:
  test:
    runs-on: ubuntu-latest
    services:
      postgres:
        image: postgres:16
        env:
          POSTGRES_PASSWORD: postgres
        ports: ["5432:5432"]
        options: >-
          --health-cmd pg_isready --health-interval 10s
          --health-timeout 5s --health-retries 5
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-go@v5
        with: { go-version: "1.22" }
      - run: gofmt -l . | tee /dev/stderr | (! read)   # fail if unformatted
      - run: go vet ./...
      - run: go test -race ./...
        env:
          FORGE_DATABASE_URL: postgres://postgres:postgres@localhost:5432/postgres?sslmode=disable
```

(Adding `golangci-lint` as a step is recommended once the code exists.)

---

## 7. Definition of Done checklist for Phase 1

- [ ] `go.mod` / `go.sum` committed; `go build ./...` succeeds.
- [ ] `cmd/forged` runs an HTTP API with `/healthz` reflecting DB health and
      graceful shutdown.
- [ ] `cmd/forge` is a Cobra CLI configured via `forge login`.
- [ ] Migrations create `users`, `ssh_keys`, `apps`; up/down both work.
- [ ] API-key auth middleware: bad/missing key → 401, valid key → through.
- [ ] `POST/GET/GET:name/DELETE` for `/api/v1/apps` implemented with the standard
      error envelope + request IDs.
- [ ] SSH key registration endpoint stores keys (unused for now).
- [ ] `forge create hello` inserts one app row + creates the repo path.
- [ ] `forge apps` / `forge info hello` / `forge destroy hello` work end to end.
- [ ] `go test ./...` passes locally and in CI.
- [ ] Code is `gofmt`-clean and `go vet`-clean.

When all boxes are checked, Phase 1's roadmap completion checks are satisfied and
you're ready for Phase 2 (first Git push deploy).

---

## 8. Common newcomer pitfalls (especially from FP)

- **Trying to be too clever with generics/abstractions early.** Idiomatic Go
  favors simple, slightly repetitive code over clever abstraction. Write the
  boring version first.
- **Organizing by "kind" instead of by feature.** Don't make a `types/` package
  and a `functions/` package. Group by domain (`app`, `store`, `auth`).
- **Defining interfaces next to the implementation.** Define them next to the
  *consumer*, keep them small.
- **Ignoring errors** (`_ = doThing()`). Handle or propagate every error; wrap
  with `%w` for context.
- **Fighting `gofmt`.** Accept it.
- **Reaching for a framework/ORM.** Std lib + chi + pgx + hand-written SQL is the
  idiomatic, maintainable choice for this project.
- **Putting logic in `main.go`.** Keep `main` thin; logic lives in `internal/`.
- **Forgetting `context.Context`** as the first arg of IO functions.

---

## 9. Reference reading

- [A Tour of Go](https://go.dev/tour/) — syntax + core concepts in an afternoon.
- [Effective Go](https://go.dev/doc/effective_go) — idioms; read the sections on
  packages, errors, and interfaces.
- [How to Write Go Code](https://go.dev/doc/code) — modules and project layout.
- [Standard Go Project Layout](https://github.com/golang-standards/project-layout).
- [Cobra](https://github.com/spf13/cobra), [chi](https://github.com/go-chi/chi),
  [pgx](https://github.com/jackc/pgx), [golang-migrate](https://github.com/golang-migrate/migrate).
