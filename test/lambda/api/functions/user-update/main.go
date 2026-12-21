package main

import (
	"fmt"

	"fixture.example/api/pkg/types"
)

func main() {
	u := types.User{ID: "u-1"}
	fmt.Println(u.ID)
}
