# Configure Silo

All options below live under `services.silo`. Set `enable = true;` on each
host. Use `mode` to choose its job.

| Mode | What runs on this host | Local PostgreSQL and Redis by default |
| --- | --- | --- |
| `integrated` | Full server, the default | Yes |
| `api` | API server, library scanner and background jobs | Yes |
| `frontend` | Frontend process without the scanner or background workers | Yes |
| `proxy` | Stream delivery connected to the core with a node key | No |
| `transcode` | Worker that takes jobs from the core | No |

See [nodes](nodes.md) for pairing, proxies and the `transcodeNodes`
declaration. Set the mode in Nix so the module knows which dependencies,
credentials and ports to configure.

## Ports

| Option | Default | Listener |
| --- | --- | --- |
| `port` | TCP 8080 | Main HTTP listener in every mode |
| `jellyfinPort` | TCP 8096 | Jellyfin API and optional Web client |
| `audiobookshelfPort` | TCP 13378 | Audiobookshelf API |
| `directUdpPort` | UDP 8094 | Direct connections |

`openFirewall` defaults to false. It opens all four ports on integrated
and API servers, even if a compatibility API is disabled. Other modes open
only `port`. To allow specific ports or interfaces, use NixOS firewall
rules instead. Silo listens on all addresses.

## Jellyfin Web

In `integrated` or `api` mode, `jellyfinWeb.enable = true;` enables Silo's
Jellyfin API and supplies the [patched web client](builds.md#what-the-lock-covers).
Silo serves the files itself. To check the default setup, open
[localhost:8096/web/](http://localhost:8096/web/) on the server.

The service mounts the package read-only at
`/var/lib/silo/compat/jellyfin-web`. If you changed the install root in
Silo, restore that path. If you disabled the Jellyfin Web UI in Silo,
turn it back on there. The module leaves that preference alone.

Update the client through the flake. Disabling the option removes the
service mount and makes any previous installation visible to Silo again.

## Media and state

`mediaDirs` lists the mounts Silo waits for. An unmounted library can make a
scan mark every file missing. Give the `silo` user read and directory traversal
permissions. To save sidecar metadata or delete media through Silo, grant
filesystem write access and set `allowMediaWrites = true;`. This makes
the listed directories writable inside the service.

Silo keeps state in `/var/lib/silo`, including artwork and the private
plugin cache. Transcodes and prepared downloads go under `/var/cache/silo`.
PostgreSQL and Redis keep their own data directories.

## Secrets

Give `secretKeyFile` a quoted absolute path to a file containing at least
32 characters. To move an existing server to a secret manager, import the
contents of `/var/lib/silo/secret-key` before setting this option.

Use `credentials` for other root-readable files. Systemd exposes them to
Silo under `/run/credentials/silo.service/`. A secret manager can replace
the literal paths below with its own path options.

```nix
services.silo = {
  secretKeyFile = "/run/secrets/silo-master";
  credentials.oidc = "/run/secrets/oidc-client-secret";
  environment.SILO_PUBLIC_URL = "https://media.example.com";
  settings = {
    plugins."silo.auth.oidc" = {
      catalog = "silo";
      config.connection = {
        issuer_url = "https://id.example.com";
        client_id = "silo";
        client_secret.fromFile = "/run/credentials/silo.service/oidc";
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
```

`settings` accepts Silo's [deployment document](https://github.com/Silo-Server/silo-server/blob/main/contracts/plugins/provisioning/v1/schema.json)
for plugins and AI providers. The module supplies `apiVersion = 1;`, writes
the document to JSON and sets `SILO_CONFIG_FILE`. To pin a plugin, set
its `version` to an exact catalog version alongside `catalog`. Silo still
downloads the plugin at runtime.

Both the document and `environment` go into the Nix store. Keep secrets in files. For
variables that need a value directly, use `environmentFiles`, a list of
paths to files with one `KEY=value` per line.

Silo applies [supported environment settings](https://github.com/Silo-Server/silo-server/blob/main/internal/config/env_settings.go)
each time an integrated or API server starts. Settings it saves to the
database become read-only in the admin UI. Removing an override lets you
edit the saved value again.

### Use sops-nix

If the host already uses [sops-nix](https://github.com/Mic92/sops-nix),
store the master key under `silo-master` in the encrypted `secrets.yaml`.
For an existing server, copy the **current** key into SOPS. Replacing it
would prevent Silo from decrypting stored credentials and backups.

```nix
{ config, ... }:
{
  sops.secrets.silo-master = {
    sopsFile = ./secrets.yaml;
    restartUnits = [ "silo.service" ];
  };

  services.silo = {
    enable = true;
    secretKeyFile = config.sops.secrets.silo-master.path;
  };
}
```

Keep the decrypted file readable only by root. Systemd passes a copy to
Silo as a credential at service start.

## Share local PostgreSQL

By default, Silo appends `pg_stat_statements` to the host's PostgreSQL
preload libraries. Other services can still add their own entries. If the
host already lists `pg_stat_statements` or you want to manage preloads
yourself, set `services.silo.database.preloadPgStatStatements = false;`.

The module creates the extension in the local `silo` database only when
PostgreSQL has loaded the library. Disabling the option leaves any existing
extension in place.

## Use existing databases

```nix
services.silo = {
  database.urlFile = "/run/secrets/postgres-url";
  redis.urlFile = "/run/secrets/redis-url";
};
```

Each file holds a connection URL. Setting one turns off the corresponding
`createLocally` default. For local services the module uses Unix sockets
and PostgreSQL peer authentication. For external PostgreSQL, give Silo
ownership of its database and install `vector`, `pg_trgm` and `citext`.
Preload `pg_stat_statements` before creating that extension. Use
`extraPackages = [ pkgs.postgresql_18 ];` if backups need a newer
`pg_dump` than the host default.

To run an integrated server without Redis, set
`redis.createLocally = false;` and omit the URL. Watch Party rooms and
cluster-wide download caps across proxies need Redis on the core. Proxies
themselves connect only to the core.

## Hardware transcoding

Enable drivers on the host. For example, on a recent Intel GPU, with
`pkgs` in scope, use the render device your system exposes.

```nix
hardware.graphics = {
  enable = true;
  extraPackages = [ pkgs.intel-media-driver ];
};
services.silo.environment = {
  SILO_HW_ACCEL = "auto";
  SILO_HW_DEVICE = "/dev/dri/renderD128";
  LIBVA_DRIVER_NAME = "iHD";
};
```

The service joins `render` and `video`. It includes `nvidia-smi` if the host
NVIDIA package provides it. For a transcode worker, use `node.hwAccel`
and `node.hwDevice` to override the core's settings.

The default `ffmpegPackage` supplies both `ffmpeg` and `ffprobe`. Keep the
FFmpeg setting in Silo on automatic discovery so each worker can use its
own binaries. `extraPackages` takes precedence on the service's search
path. `subtitleFonts` defaults to Noto and Noto CJK for burned-in text.

If a driver under `/run/opengl-driver` needs a newer glibc than the cached
FFmpeg provides, build with the host's nixpkgs by adding this to your flake.

```nix
inputs.silo-nix.inputs.nixpkgs.follows = "nixpkgs";
```

## Package overrides

The module uses `silo-node` for transcode workers and `silo-server` for the
other modes. Set `package` to replace the executable. A custom
`jellyfinWeb.package` needs a `current/` directory with Silo's metadata,
source notice, license and built assets. To use Silo's mutable installer,
leave `jellyfinWeb.enable` off and add `pkgs.git` and `pkgs.nodejs_24` to
`extraPackages`. That installer downloads and builds code on the server.

## Moving from a container

Stop the old server before starting the new one against the same data.
Restore the database and state, keep the same master key and mount the
libraries at the same absolute paths. Check the artwork path before the
first start. Silo records it in `artwork.storage_identity` and refuses
a different directory. The omnibus image normally records
`/config/silo/artwork` unless a mount replaced its `/var/lib/silo` symlink.

The service runs without `CAP_NET_ADMIN`. Silo can log warnings about BBR
and send buffers at startup. Set `environment.SILO_NET_TCP_SEND_BUFFER = "off";`
to stop requesting larger buffers.
