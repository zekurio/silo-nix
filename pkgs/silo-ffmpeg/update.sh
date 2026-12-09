#!/usr/bin/env nix-shell
#!nix-shell -i bash -p curl jq nix
# shellcheck shell=bash
# Pins silo-ffmpeg to the newest release of Silo's filter overlay.
#
# Each release targets one jellyfin-ffmpeg release. The package refuses to
# build when nixpkgs carries another, so an update that is ahead of nixpkgs
# fails its checks and waits.
set -euo pipefail

root=$(git rev-parse --show-toplevel)
release=${1:-$root/pkgs/silo-ffmpeg/release.json}
repo=Silo-Server/silo-ffmpeg

# GitHub allows few unauthenticated API requests per address, and CI runners
# share addresses.
auth=()
if [[ -n ${GITHUB_TOKEN:-} ]]; then
  auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

current=$(jq -r .version "$release")
tag=$(curl -fsSL "${auth[@]}" "https://api.github.com/repos/$repo/releases/latest" | jq -r .tag_name)
version=${tag#v}

if [[ ! $version =~ ^[0-9.]+-silo[0-9]+$ ]]; then
  echo "unexpected silo-ffmpeg release tag '$tag'" >&2
  exit 1
fi

if [[ $version == "$current" ]]; then
  echo "silo-ffmpeg is already at $version"
  exit 0
fi

hash=$(nix --extra-experimental-features 'nix-command flakes' \
  flake prefetch --json "github:$repo/$tag" | jq -r .hash)

updated=$(jq --arg version "$version" --arg hash "$hash" '.version = $version | .hash = $hash' "$release")
printf '%s\n' "$updated" >"$release"

echo "silo-ffmpeg: $current -> $version"
