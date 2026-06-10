.PHONY: build build-forged build-forge test lint dev clean migrate-up migrate-down migrate-create

# Build all binaries
build: build-forged build-forge

build-forged:
	go build -o bin/forged ./cmd/forged

build-forge:
	go build -o bin/forge ./cmd/forge

# Run tests
test:
	go test -race -count=1 ./...

# Run integration tests (requires DATABASE_URL)
test-integration:
	go test -race -count=1 -tags=integration ./...

# Lint
lint:
	golangci-lint run ./...

# Run the daemon in development mode
dev:
	go run ./cmd/forged

# Clean build artifacts
clean:
	rm -rf bin/

# Database migrations (requires DATABASE_URL and golang-migrate CLI)
migrate-up:
	migrate -path migrations -database "$(DATABASE_URL)" up

migrate-down:
	migrate -path migrations -database "$(DATABASE_URL)" down 1

migrate-create:
	migrate create -ext sql -dir migrations -seq $(name)
