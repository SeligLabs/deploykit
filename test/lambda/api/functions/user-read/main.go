package main

import (
	"encoding/json"
	"os"

	"fixture.example/api/pkg/types"
)

// dir is set with -X by a build that leaks its checkout path
// (FIXTURE_LEAK_PATH, test/run.sh's lambda_check_unstable).
var dir string

func main() {
	_ = json.NewEncoder(os.Stdout).Encode(types.User{ID: "u-1", Name: dir})
}
