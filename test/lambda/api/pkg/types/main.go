// Package types is what every function imports, as an app's pkg/types.
package types

// User is a stored user.
type User struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}
