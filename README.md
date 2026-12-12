<img src="docs/icon.svg" align="right" width="108" alt="">

# silo-nix

Run [Silo](https://siloserver.org) on NixOS. One module can start a media
server with PostgreSQL and Redis, add a GPU worker on another machine, or
run a streaming proxy. This community flake supports `x86_64-linux` and
`aarch64-linux`.

[Nodes](docs/nodes.md) · [Options and secrets](docs/configuration.md) · [Binary cache](#binary-cache) · [Builds and updates](docs/builds.md)

## Start a server

Add this input to your system flake and include `silo-nix` in the arguments
to `outputs`.

```nix
inputs.silo-nix.url = "github:zekurio/silo-nix";
```

Add the module to your host's existing `modules` list. Keep your hardware
and host configuration in the list too.

```nix
modules = [
  ./configuration.nix
  silo-nix.nixosModules.default
  {
    services.silo = {
      enable = true;
      mediaDirs = [ "/tank/media" ];
    };
    users.users.silo.extraGroups = [ "media" ];
  }
];
```

Use the directory and group that own your library. Silo waits for those
mounts before scanning. Add the library in the web app after setup.

Rebuild the host and open [localhost:8080](http://localhost:8080) to create
the owner account. For a remote server, run `ssh -L 8080:localhost:8080 host`
first. The default firewall stays closed. Set `services.silo.openFirewall = true`
to allow direct access to all four [server ports](docs/configuration.md#ports).

```sh
curl -fsS http://localhost:8080/api/v1/health
journalctl -u silo.service -f
```

**Back up `/var/lib/silo/secret-key` separately.** Silo generates it on
first start and needs it to decrypt stored credentials and backups. You can
supply [your own key](docs/configuration.md#secrets) before the first start.

## Add Jellyfin Web

```nix
services.silo.jellyfinWeb.enable = true;
```

Open [localhost:8096/web/](http://localhost:8096/web/). If you connect over
SSH, add `-L 8096:localhost:8096` to the tunnel above. Silo's own UI stays
on port 8080. Jellyfin clients can use the API without the browser app.

Nix builds the client at Silo's pinned commit and applies its playback
patch. The service mounts the result read-only over its default install
directory. It can serve the client offline without Git or npm. Update
the client through the flake. Turning the option off reveals any earlier
install.

If you changed the install root in Silo, restore
`/var/lib/silo/compat/jellyfin-web`. If you disabled the Web UI in Silo,
turn it back on there. The module enables the compatibility API and leaves
that separate UI preference alone.

## Run the tools

```sh
nix run github:zekurio/silo-nix#ffmpeg -- -hide_banner -filters | grep silo_
nix run github:zekurio/silo-nix#ffprobe -- -hide_banner movie.mkv
```

| Package | Contents |
| --- | --- |
| `silo-server` or `default` | `silo` with its web app, maintenance commands and FFmpeg on the search path |
| `silo-node` | Transcode worker without the web app or libvips. [Pair it with a core](docs/nodes.md). |
| `silo-ffmpeg` | Jellyfin FFmpeg with Silo's tone mapping and GPU subtitle filters, plus `ffprobe` |
| `silo-jellyfin-web` | Client assets, license and Silo install metadata under `current/` |

The module selects the packages for you. To use one directly, take it from
`silo-nix.packages.${system}` or add `silo-nix.overlays.default` to your
overlays. The `silo` package in nixpkgs is an unrelated MinIO fork.

## Binary cache

CI publishes signed builds for both architectures. To use them, add this
to the machine that builds your system and rebuild once before adding Silo.

```nix
nix.settings = {
  extra-substituters = [ "https://cache.zekurio.me/zekurio" ];
  extra-trusted-public-keys = [ "zekurio:G+JTWo2guoIkJkulhc/yIuW5iP2HSihgqxYWofoTISg=" ];
};
```

Keep this flake's nixpkgs pin for cache hits. The overlay and
`inputs.silo-nix.inputs.nixpkgs.follows = "nixpkgs";` use your nixpkgs
instead. That can help with [GPU driver mismatches](docs/configuration.md#hardware-transcoding).

## Upgrade

Commit your system's `flake.lock`. Use the same lock on the core and its
nodes. Back up the database and key before upgrading. Silo runs migrations
at startup and a NixOS rollback leaves the database at the newer schema.

```sh
nix flake update silo-nix
```

Review the lock change and rebuild the hosts. See [how the pins and VM tests
work](docs/builds.md) or [move an existing container install](docs/configuration.md#moving-from-a-container).
