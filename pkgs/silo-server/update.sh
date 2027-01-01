#!/usr/bin/env nix-shell
#!nix-shell -i bash -p curl jq nix
# shellcheck shell=bash
# Pin the latest published release. Set SILO_SERVER_VERSION to a specific
# version or to dev for a snapshot of main.
set -euo pipefail

root=$(git rev-parse --show-toplevel)
release=${1:-$root/pkgs/silo-server/release.json}
repo=Silo-Server/silo-server
fake=sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=

nix() {
  local extra=()
  if [[ -n ${GITHUB_TOKEN:-} ]]; then
    extra=(--option extra-access-tokens "github.com=$GITHUB_TOKEN")
  fi
  command nix --extra-experimental-features 'nix-command flakes' "${extra[@]}" "$@"
}

# GitHub allows few unauthenticated API requests per address, and CI runners
# share addresses.
auth=()
if [[ -n ${GITHUB_TOKEN:-} ]]; then
  auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

api=https://api.github.com/repos/$repo
current=$(jq -er .version "$release")
requested=${SILO_SERVER_VERSION:-latest}
if [[ $requested == dev ]]; then
  ref=main
else
  if [[ $requested == latest ]]; then
    ref=$(curl -fsSL "${auth[@]}" "$api/releases/latest" | jq -er .tag_name)
  else
    ref="v${requested#v}"
  fi
  if [[ ! $ref =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
    echo "unexpected silo-server release tag '$ref'" >&2
    exit 1
  fi
  version=${ref#v}
  # A published version is immutable. Don't follow a moved tag or let a
  # withdrawal of the latest release roll back a migrated database.
  if [[ $version == "$current" ]]; then
    echo "silo-server is already at $version"
    exit 0
  fi
  if [[ $requested == latest && $current != 0-unstable-* ]] &&
    ! printf '%s\n' "$current" "$version" | sort -VC; then
    echo "refusing to downgrade silo-server from $current to $version" >&2
    exit 1
  fi
fi

# Resolve the tag itself. A release's target_commitish can be a branch.
commit=$(curl -fsSL "${auth[@]}" "$api/commits/$ref")
rev=$(jq -er '.sha | select(test("^[0-9a-f]{40}$"))' <<<"$commit")
commitDate=$(jq -er .commit.committer.date <<<"$commit")
if [[ $requested == dev ]]; then
  version=0-unstable-$(date -ud "$commitDate" +%F)
  if [[ $version == "$current" && $rev == "$(jq -er .rev "$release")" ]]; then
    echo "silo-server is already at $version (${rev:0:12})"
    exit 0
  fi
fi

sourceInfo=$(nix flake prefetch --json "github:$repo/$rev")
hash=$(jq -er .hash <<<"$sourceInfo")
src=$(jq -er .storePath <<<"$sourceInfo")

goMod=$(<"$src/go.mod")
go=$(sed -n 's/^go \([0-9.]*\)[[:space:]]*$/\1/p' <<<"$goMod")
if [[ $go != *.*.* ]]; then
  toolchain=$(sed -n 's/^toolchain go\([0-9.]*\)[[:space:]]*$/\1/p' <<<"$goMod")
  if [[ -n $toolchain ]]; then
    go=$toolchain
  fi
fi
if [[ $go != 1.27.* ]]; then
  echo "go.mod asks for Go '$go', and package.nix builds with go_1_27. Change both." >&2
  exit 1
fi
goHash=$(jq -r .go.hash "$release")
if [[ $go != "$(jq -r .go.version "$release")" ]]; then
  goHash=$(nix store prefetch-file --json "https://go.dev/dl/go$go.src.tar.gz" | jq -r .hash)
fi

backup=$(mktemp)
cp "$release" "$backup"
cleanup() {
  local status=$?
  if ((status != 0)); then
    cp "$backup" "$release"
  fi
  rm -f "$backup"
}
trap cleanup EXIT

write() {
  local tmp
  tmp=$(mktemp "$(dirname "$release")/.release.XXXXXX")
  jq "$@" "$release" >"$tmp"
  mv "$tmp" "$release"
}

# The hash a fixed-output derivation reports when it is built with a fake one.
learn() {
  local log hash
  log=$(nix build --no-link "$root#$1" 2>&1) || true
  hash=$(sed -n 's/^ *got: *//p' <<<"$log" | head -n 1)
  if [[ -z $hash ]]; then
    printf '%s\n' "$log" >&2
    echo "building $1 did not report a hash" >&2
    exit 1
  fi
  printf '%s\n' "$hash"
}

# The jq programs below name jq's own variables, not the shell's.
# shellcheck disable=SC2016
{
  write --arg version "$version" --arg rev "$rev" --arg commitDate "$commitDate" \
    --arg hash "$hash" --arg go "$go" --arg goHash "$goHash" --arg fake "$fake" '
      .version = $version | .rev = $rev | .commitDate = $commitDate | .hash = $hash
      | .go = { version: $go, hash: $goHash }
      | .pnpmDepsHash = $fake | .vendorHash = $fake'

  pnpmHash=$(learn silo-server.web.pnpmDeps)
  write --arg hash "$pnpmHash" '.pnpmDepsHash = $hash'
  vendorHash=$(learn silo-server.goModules)
  write --arg hash "$vendorHash" '.vendorHash = $hash'

  webVersion=$(awk '$1 == "const" && $2 == "DefaultJellyfinWebVersion" {print $4}' \
    "$src/internal/config/config.go" | tr -d '"')
  webRev=$(awk -v v="\"$webVersion\":" '$1 == v {print $2}' \
    "$src/internal/jellycompat/web_component.go" | tr -d '",')
  if [[ ! $webVersion =~ ^[0-9.]+$ || ! $webRev =~ ^[0-9a-f]{40}$ ]]; then
    echo "Missing Silo pin for Jellyfin Web '$webVersion'" >&2
    exit 1
  fi
  if [[ $webRev != "$(jq -r .jellyfinWeb.rev "$release")" || $webVersion != "$(jq -r .jellyfinWeb.version "$release")" ]]; then
    webInfo=$(nix flake prefetch --json "github:jellyfin/jellyfin-web/$webRev")
    webHash=$(jq -er .hash <<<"$webInfo")
    webDate=$(jq -er '.locked.lastModified | todateiso8601' <<<"$webInfo")
    write --arg version "$webVersion" --arg rev "$webRev" --arg date "$webDate" \
      --arg hash "$webHash" --arg fake "$fake" '
        .jellyfinWeb = { version: $version, rev: $rev, commitDate: $date, hash: $hash, npmDepsHash: $fake }'
    npmHash=$(learn silo-jellyfin-web.npmDeps)
    write --arg hash "$npmHash" '.jellyfinWeb.npmDepsHash = $hash'
    echo "Pinned Jellyfin Web $webVersion to $webRev"
  fi
}

echo "silo-server: $current -> $version (${rev:0:12})"
