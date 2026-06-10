// Package auth provides API key and SSH key authentication utilities.
//
// API keys are generated with crypto/rand and stored as bcrypt hashes.
// SSH public keys are parsed to extract fingerprints for lookup.
package auth
