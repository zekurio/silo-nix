# silo-nix

Run [Silo](https://siloserver.org) on NixOS with local PostgreSQL and Redis.
You can also run a GPU worker or streaming proxy on a separate machine.

This community flake supports `x86_64-linux` and `aarch64-linux`.

[Nodes](docs/nodes.md) · [Options and secrets](docs/configuration.md) · [Binary cache](#binary-cache) · [Builds and updates](docs/builds.md)

## Start a server

If you're [moving from a container](docs/configuration.md#moving-from-a-container),
check the data paths before the first start.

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

## Jellyfin client compatibility

Enable Jellyfin Web if your client loads its interface from the server,
like [Jellyfin for LG webOS](https://github.com/jellyfin/jellyfin-webos).
Clients with their own interface, including [Jellyfin for Samsung Tizen](https://github.com/jellyfin/jellyfin-tizen),
only need Silo's Jellyfin API.

```nix
services.silo.jellyfinWeb.enable = true;
```

Connect the app to your Silo server at `http://<server>:8096` by default.
The TV needs network access to that port. Silo serves [Jellyfin Web](docs/configuration.md#jellyfin-web)
at `/web/` on the same port and keeps its own interface on port 8080.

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

This flake follows [Silo releases](https://github.com/Silo-Server/silo-server/releases)
rather than every merge to `main`. Your system's `flake.lock` pins the
[server version](pkgs/silo-server/release.json) until you update the input.
Commit the lock and use it on the core and all nodes. For a specific release
or a snapshot of `main`, see [Refresh pins](docs/builds.md#refresh-pins).

Read the release notes before upgrading. The [v0.24.0 notes](https://github.com/Silo-Server/silo-server/releases/tag/v0.24.0)
cover changes to proxies, transcode nodes and API scripts. Back up the
database, configuration and secret key, and verify that you can restore
them. A NixOS rollback won't undo database migrations.

```sh
nix flake update silo-nix
```

Review the lock change and rebuild. For a [multi-host setup](docs/nodes.md),
stop all old API servers before starting the new ones. Upgrade transcode
nodes next, then proxies, all in the same maintenance window.
