# silo-nix

[Silo](https://siloserver.org) is a self-hosted media server. This flake
packages the server and its FFmpeg, and has a NixOS module that runs Silo
without a container.

## Packages

| Package | What it is |
| --- | --- |
| `silo-server` | The `silo` binary with the web app embedded. It finds `silo-ffmpeg` on its `PATH`. |
| `silo-ffmpeg` | nixpkgs' `jellyfin-ffmpeg` with Silo's tone-mapping and subtitle filters. Upstream builds its FFmpeg from the same base. |

Upstream has no releases and builds its images from `main`, so `silo-server`
follows `main` too. A workflow pins the newest commit once a day. The pin
lands only when both packages build and a NixOS VM test boots the server
against PostgreSQL and Redis.

`silo-server` builds with the Go release that upstream's `go.mod` names.
nixpkgs can trail a new Go patch release by days, and until it catches up the
package compiles that Go itself.

The web app's build skips upstream's type check. That check runs a prebuilt
binary that does not start in the Nix sandbox, and the bundle does not depend
on it.

## Binary cache

CI builds both packages for `x86_64-linux` and `aarch64-linux` and pushes them
to [Cachix](https://zekurio.cachix.org). Without the cache you compile FFmpeg,
which takes about ten minutes on a 16-core machine.

```nix
{
  nix.settings = {
    extra-substituters = [ "https://zekurio.cachix.org" ];
    extra-trusted-public-keys = [ "zekurio.cachix.org-1:mv0mACvSLZtBkXXh5YDPPXmFBJ/eO+VkSzep6LJZrAg=" ];
  };
}
```

The cache holds packages built with this flake's nixpkgs. If you set
`inputs.nixpkgs.follows` on this flake or take the packages from the overlay,
Nix builds them with your nixpkgs and misses the cache.
[Hardware transcoding](#hardware-transcoding) explains when that is worth it.

## NixOS module

```nix
{
  inputs.silo-nix.url = "github:zekurio/silo-nix";

  outputs = { nixpkgs, silo-nix, ... }: {
    nixosConfigurations.host = nixpkgs.lib.nixosSystem {
      modules = [
        silo-nix.nixosModules.default
        {
          services.silo = {
            enable = true;
            mediaDirs = [ "/tank/media" ];
          };
          # Read access to the libraries.
          users.users.silo.extraGroups = [ "media" ];
        }
      ];
    };
  };
}
```

That starts Silo on port 8080 with a `silo` database in the host's PostgreSQL,
a Redis server of its own, and a generated secret key. Open
`http://host:8080` to create the owner account. Silo listens on every address,
and the firewall stays closed unless you set `openFirewall`.

State lives in `/var/lib/silo` and transcodes in `/var/cache/silo`. Neither
path is an option, because upstream's defaults for artwork and the Jellyfin
Web install point into `/var/lib/silo`.

### Options

| Option | Default | Effect |
| --- | --- | --- |
| `package` | this flake's `silo-server` | The server to run. |
| `port` | `8080` | Web app and API. |
| `jellyfinPort` | `8096` | Jellyfin-compatible API. |
| `audiobookshelfPort` | `13378` | Audiobookshelf-compatible API. |
| `directUdpPort` | `8094` | UDP port for direct connections. |
| `openFirewall` | `false` | Opens the four ports above (TCP and direct UDP). |
| `secretKeyFile` | `null` | File holding `SECRET_KEY`. Null generates one in `/var/lib/silo/secret-key`. |
| `settings` | `{ }` | Deployment document, passed as `SILO_CONFIG_FILE`. Declares plugins. |
| `environment` | `{ }` | Extra variables. They win over the module's own. |
| `environmentFiles` | `[ ]` | `KEY=value` files for variables that must stay out of the store. |
| `credentials` | `{ }` | Secret files handed to the service at `/run/credentials/silo.service/<name>`. |
| `mediaDirs` | `[ ]` | Library directories. The service waits for their mounts. |
| `allowMediaWrites` | `false` | Lets Silo write to `mediaDirs`. |
| `extraPackages` | `[ ]` | Packages put first on the service's `PATH`. |
| `subtitleFonts` | Noto and Noto CJK | Fonts for burned-in text subtitles. |
| `database.createLocally` | `true` | Creates the database, role and extensions. |
| `redis.createLocally` | `true` | Runs `redis-silo` on a Unix socket. |

### Secrets

Back up the secret key. Silo encrypts stored credentials and its backups with
it, and a backup is unreadable without the key of the server that took it.

A secret in `settings` goes in as `{ fromFile = "<path>"; }`. Pass the file
through `credentials` and root can stay its only reader:

```nix
{
  services.silo = {
    secretKeyFile = config.sops.secrets.silo_secret_key.path;
    credentials.oidc-client-secret = config.sops.secrets.silo_oidc_client_secret.path;
    environment.SILO_PUBLIC_URL = "https://media.example.com";
    settings = {
      apiVersion = 1;
      plugins."silo.auth.oidc" = {
        catalog = "silo";
        config.connection = {
          issuer_url = "https://id.example.com";
          client_id = "silo";
          client_secret.fromFile = "/run/credentials/silo.service/oidc-client-secret";
        };
        auth_binding = {
          capability_id = "oidc";
          enabled = true;
          auto_provision = true;
          callback = "stable";
        };
      };
    };
  };
}
```

Silo stores a `SILO_*` variable from `environment` on every start and makes
that setting read-only in the admin UI.

### Hardware transcoding

The service runs in the `render` and `video` groups and has no device
restrictions. On hosts with `hardware.nvidia` enabled, `nvidia-smi` is added to
the service's `PATH` so GPU detection and utilization metrics work. Point Silo
at the GPU with variables such as `SILO_HW_ACCEL = "auto"`,
`SILO_HW_DEVICE = "/dev/dri/renderD128"` and, for Intel,
`LIBVA_DRIVER_NAME = "iHD"`. The drivers come from the host's
`hardware.graphics`.

FFmpeg loads those drivers from `/run/opengl-driver`, which your nixpkgs
built, while the cached `silo-ffmpeg` links this flake's glibc. A driver built
against a newer glibc than FFmpeg's can fail to load. If that happens, build
the packages with your nixpkgs and accept the cache miss:

```nix
{
  inputs.silo-nix.inputs.nixpkgs.follows = "nixpkgs";
}
```

### Moving from the container image

The module does not migrate a container install. Three things have to match
for the data to carry over:

- The `SECRET_KEY`. Without it Silo cannot read the credentials stored in the
  database.
- The library paths. Silo stores absolute paths, so mount the libraries where
  the container saw them.
- The artwork path. Silo records it in `artwork.storage_identity` and refuses
  a directory at another path. The omnibus image records
  `/config/silo/artwork` unless `/var/lib/silo` was mounted over its symlink.

### What the module leaves out

Silo's Jellyfin Web installer clones and builds the client at run time with
`git` and `npm`. The service has neither on its `PATH`, so add both through
`extraPackages` if you want the installer. Silo serves the result from
`/var/lib/silo/compat/jellyfin-web`, and an install the container made there
carries over with the state directory.

Upstream's compose file grants `CAP_NET_ADMIN` so Silo can pick BBR and larger
send buffers on its sockets. The service runs without capabilities and logs a
warning about both at start. Behind a reverse proxy on the same host neither
matters, and `SILO_NET_TCP_SEND_BUFFER = "off"` silences the second warning.

The module runs the one integrated server. It does not set up transcode or
proxy nodes.

## Updating

```sh
pkgs/silo-server/update.sh   # newest commit on upstream's main
pkgs/silo-ffmpeg/update.sh   # newest silo-ffmpeg release
nix flake check              # builds both and runs the VM test
```

Each script rewrites the `release.json` beside it. The `silo-ffmpeg` build
fails on purpose when a new overlay targets a `jellyfin-ffmpeg` release that
nixpkgs does not have yet.

## Prior work

Silo is not in nixpkgs. The `silo` package there is an unrelated MinIO fork.
Several people package the server in their own configurations, and this flake
borrows from them. [fosskar/nixfiles](https://github.com/fosskar/nixfiles)
worked out how to build `silo-ffmpeg` on top of `jellyfin-ffmpeg`, and this
flake does the same. The others are
[wimpysworld/nix-config](https://github.com/wimpysworld/nix-config),
[ethnt/e10](https://github.com/ethnt/e10),
[greysilly7/nixos-config](https://github.com/greysilly7/nixos-config) and
[guemidiborhane/dotfiles](https://github.com/guemidiborhane/dotfiles).
