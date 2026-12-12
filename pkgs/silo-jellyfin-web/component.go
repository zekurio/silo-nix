// The build appends the pinned server's patch and metadata functions here.
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

func check(err error) {
	if err != nil {
		log.Fatal(err)
	}
}

func main() {
	if os.Args[1] == "patch" {
		check(patchManagedWebSources("."))
		return
	}
	dir, version, commit, date := os.Args[1], os.Args[2], os.Args[3], os.Args[4]
	sum, err := directoryChecksum(dir)
	check(err)
	metadata := WebComponentMetadata{
		Component:    "jellyfin-web",
		SourceURL:    DefaultWebSourceURL,
		Version:      version,
		Tag:          "v" + version,
		CommitSHA:    commit,
		Checksum:     "sha256:" + sum,
		BuildCommand: "npm ci && npm run build:production",
		InstalledAt:  date, // Source commit time, so rebuilds have the same metadata.
		Modified:     true,
		Patches:      []string{webSeekReanchorPatch},
		License:      "GPL-2.0",
	}
	check(writeWebMetadata(dir, metadata))
	check(writeWebSourceFile(dir, metadata))
}
