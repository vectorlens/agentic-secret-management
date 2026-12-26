// Command agentic-secret-management-1password reads 1Password for the app that started it. It holds no rules:
// whoever holds its standard input decides, and that is only the app.
package main

import (
	"flag"
	"fmt"
	"os"
)

var version = "dev"

func main() {
	account := flag.String("account", "", "1Password account name as shown in its app, or account ID")
	flag.Parse()
	if *account == "" {
		fmt.Fprintln(os.Stderr, "missing -account")
		os.Exit(2)
	}
	if err := serve(os.Stdin, os.Stdout, &onePassword{account: *account}); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
