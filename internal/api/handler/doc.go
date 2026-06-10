// Package handler contains HTTP request handlers for the Forge API.
//
// Each handler group (apps, users, health, keys) is defined in its own file.
// Handlers depend on store interfaces, never on concrete database implementations.
package handler
