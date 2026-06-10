// Package store defines the data access interfaces for Forge.
//
// Concrete implementations live in sub-packages (e.g. store/postgres).
// Handlers and business logic depend only on the interfaces defined here,
// making it possible to swap storage backends or use test doubles.
package store
