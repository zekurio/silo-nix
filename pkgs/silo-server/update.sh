#!/usr/bin/env nix-shell
#!nix-shell -i bash -p curl jq nix
# shellcheck shell=bash
# Pins silo-server to the newest commit on upstream's main branch.
#
# Upstream has no releases, so the version is the commit's date. The Go
# release comes from the commit's go.mod, and the two dependency hashes from
# building their fetchers.
set -euo pipefail

root=$(git rev-parse --show-toplevel)
release=${1:-$root/pkgs/silo-server/release.json}
repo=Silo-Server/silo-server
fake=sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=

nix() {
  command nix --extra-experimental-features 'nix-command flakes' "$@"
}

# GitHub allows few unauthenticated API requests per address, and CI runners
# share addresses.
auth=()
if [[ -n ${GITHUB_TOKEN:-} ]]; then
  auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

current=$(jq -r .rev "$release")
commit=$(curl -fsSL "${auth[@]}" "https://api.github.com/repos/$repo/commits/main")
rev=$(jq -r .sha <<<"$commit")

if [[ $rev == "$current" ]]; then
  echo "silo-server is already at ${rev:0:12}"
  exit 0
fi

version=0-unstable-$(date -ud "$(jq -r .commit.committer.date <<<"$commit")" +%F)
hash=$(nix flake prefetch --json "github:$repo/$rev" | jq -r .hash)

go=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$rev/go.mod" | sed -n 's/^go \([0-9.]*\)$/\1/p')
if [[ $go != 1.27.* ]]; then
  echo "go.mod asks for Go '$go', and package.nix builds with go_1_27. Change both." >&2
  exit 1
fi
goHash=$(jq -r .go.hash "$release")
if [[ $go != "$(jq -r .go.version "$release")" ]]; then
  goHash=$(nix store prefetch-file --json "https://go.dev/dl/go$go.src.tar.gz" | jq -r .hash)
fi

write() {
  local updated
  updated=$(jq "$@" "$release")
  printf '%s\n' "$updated" >"$release"
}

# The hash a fixed-output derivation reports when it is built with a fake one.
learn() {
  local log hash
  log=$(nix build --no-link "$root#silo-server.$1" 2>&1) || true
  hash=$(sed -n 's/^ *got: *//p' <<<"$log")
  if [[ -z $hash ]]; then
    printf '%s\n' "$log" >&2
    echo "building silo-server.$1 did not report a hash" >&2
    exit 1
  fi
  printf '%s\n' "$hash"
}

# The jq programs below name jq's own variables, not the shell's.
# shellcheck disable=SC2016
{
  write --arg version "$version" --arg rev "$rev" --arg hash "$hash" \
    --arg go "$go" --arg goHash "$goHash" --arg fake "$fake" '
      .version = $version | .rev = $rev | .hash = $hash
      | .go = { version: $go, hash: $goHash }
      | .pnpmDepsHash = $fake | .vendorHash = $fake'

  write --arg hash "$(learn web.pnpmDeps)" '.pnpmDepsHash = $hash'
  write --arg hash "$(learn goModules)" '.vendorHash = $hash'
}

echo "silo-server: ${current:0:12} -> ${rev:0:12} ($version)"
