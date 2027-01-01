# Build and update the flake

```sh
nix build .#silo-server .#silo-node .#silo-ffmpeg .#silo-jellyfin-web --no-link
nix flake check --all-systems --no-build
nix flake check -L
```

CI builds packages on x86-64 and ARM Linux. The x86-64 runner has KVM
and runs two NixOS tests. [The instance test](../tests/instance.nix)
checks local services, key persistence, PostgreSQL tools for backups,
CPU tone mapping and offline Jellyfin Web delivery. [The node test](../tests/nodes.nix)
starts an API server, a transcode node and a proxy on an isolated network.

## What the lock covers

The system flake lock pins this repository. Its [own lock](../flake.lock)
pins nixpkgs, including the Jellyfin FFmpeg base. The
[server pin](../pkgs/silo-server/release.json) records the Silo version,
the commit behind its Git tag, the Go version, dependency hashes and the
Jellyfin Web commit. Both binaries report the release version in
`silo node version` and the admin dashboard. They use the commit date as
the build time so it stays the same across rebuilds.

The web build runs `pnpm exec tsc -b` before Vite bundles the app for the
server. This uses upstream's TypeScript fallback because the prebuilt
`tsrs` binary expects a dynamic linker outside the Nix store.

If nixpkgs trails the Go patch version in `go.mod`, the package builds
that release from the pinned Go sources. The worker uses upstream's
`silo_node` build tag with the same vendored Go dependencies.

The [FFmpeg build](../pkgs/silo-ffmpeg/package.nix) compares the Jellyfin
FFmpeg version in nixpkgs with the one in the Silo overlay's `UPSTREAM.env`.
It stops on a mismatch. The install checks run upstream's color tests,
verify GPU filters and exercise software tone mapping.

The [Jellyfin Web build](../pkgs/silo-jellyfin-web/package.nix) checks
Silo's default version and commit, then uses the server's own patch and
metadata functions. The install timestamp is the Jellyfin Web commit time.
Run `nix build --rebuild .#silo-jellyfin-web` after the first build to have
Nix compare the outputs.

The lock doesn't capture databases, secret files, media, hardware drivers
or plugins Silo downloads at runtime. Keep backups of mutable state and
commit the Nix configuration that points to it.

## Refresh pins

```sh
bash pkgs/silo-server/update.sh
bash pkgs/silo-ffmpeg/update.sh
nix flake update nixpkgs
nix flake check -L
```

The daily [update workflow](../.github/workflows/update.yml) checks for
[new Silo releases](https://github.com/Silo-Server/silo-server/releases/latest)
and tests each pin change before merging it. It picks up weekly minor
releases and intervening patches, skips prereleases and won't downgrade
an existing release pin.

To pin a specific release or try unreleased changes in a local checkout,
replace the server update command with one of these:

```sh
SILO_SERVER_VERSION=0.24.0 bash pkgs/silo-server/update.sh
SILO_SERVER_VERSION=dev bash pkgs/silo-server/update.sh
```

`dev` pins the current commit on upstream's `main`. The binaries report its
short commit ID instead of a release version. `SILO_SERVER_VERSION` only
affects the update script. Commit the new pin and point your system's
flake input at that checkout or fork. Before switching back from `dev`,
check that the release includes any migrations the snapshot applied.

When the server changes its Jellyfin Web default, the server update brings
the matching client with it. If the FFmpeg base and overlay move together,
update both pins on one branch and test them together.

## Prior work

Several people package the server in their own configurations, and this flake
borrows from them. [fosskar/nixfiles](https://github.com/fosskar/nixfiles)
worked out how to build `silo-ffmpeg` on top of `jellyfin-ffmpeg`, and this
flake does the same. The others are
[wimpysworld/nix-config](https://github.com/wimpysworld/nix-config),
[ethnt/e10](https://github.com/ethnt/e10),
[greysilly7/nixos-config](https://github.com/greysilly7/nixos-config) and
[guemidiborhane/dotfiles](https://github.com/guemidiborhane/dotfiles).
