// Package api provides the HTTP API server for the Forge daemon.
//
// It wires together the Chi router, middleware stack, and request handlers.
// The server exposes both public endpoints (authenticated via API key)
// and internal endpoints (bound to localhost only).
package api
