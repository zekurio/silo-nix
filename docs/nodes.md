# Run Silo on several hosts

Import `silo-nix.nixosModules.default` on each host. Each runs one
`silo.service`. An integrated server can use remote workers. Keep it in
that mode if you just want to move transcoding to another machine.

## Add a transcode node

Choose an ID higher than any node ID the server has issued, including
deleted nodes. On a fresh server, 17 works. Run this once in Bash on a
trusted machine. The ID is part of the key.

```sh
umask 077
nix run github:zekurio/silo-nix -- node-key generate --id 17 > encoder.key
```

Use your secret manager to put the same file at `/run/secrets/encoder` on
the core and the worker. Keep it out of Git. Only root needs read access.

On the core, declare the address it uses to reach the worker. This example
assumes HTTPS proxies in front of both machines, each forwarding to its
local Silo port.

```nix
services.silo.transcodeNodes.encoder = {
  url = "https://encoder.example.com";
  keyFile = "/run/secrets/encoder";
};
```

On the worker, give Silo the address it uses to reach the core.

```nix
services.silo = {
  enable = true;
  mode = "transcode";
  node = {
    coreUrl = "https://media.example.com";
    keyFile = "/run/secrets/encoder";
    sourceAccess = "core";
    maxTranscodes = 2;
  };
};
```

Rebuild the core first. The worker starts listening after it reads its
configuration from the core. From the core, check the return path with
`curl -fsS https://encoder.example.com/api/v1/health`. Check the worker's
journal if the connection fails. A rejected key usually means the two
machines have different files.

With `sourceAccess = "core"`, the worker reads media over HTTP. For a
shared filesystem, use `"local"`, set `mediaDirs` and grant read access
on the worker too. Match the core's paths or configure path mappings in
Silo. The worker needs neither the master key nor database access.

If you already issued a key in Silo, skip key generation and the declaration
on the core. Use that key in `node.keyFile`. To try the worker outside NixOS,
run the following in a writable directory.

```sh
SILO_CORE_URL=https://media.example.com SILO_NODE_KEY_FILE="$PWD/encoder.key" \
  nix run github:zekurio/silo-nix#silo-node
```

### Change a declaration

The core uses the name and URL in `transcodeNodes` when creating a worker.
To change either later, set `node.name` or `node.url` on the worker, or
edit it in Silo. To rotate a deployment-managed key, generate
another for the same ID, deploy it on both hosts and restart both services.
Changes to the contents of a file at a stable path need a service restart.

The core reads the whole `transcodeNodes` set on startup. A missing entry
returns that node to admin control. Its key still works. Set `transcodeNodes = { };`
to release all of them. Omitting the option or setting it to `null` leaves
the previous declarations alone.

## Add a proxy

A proxy needs the same PostgreSQL database, Redis instance and master key
as the core. The default local sockets work on one host. For a remote
proxy, first arrange authenticated connections over a private network
and give both hosts the corresponding URL files. Each file contains a
single URL, without a variable name.

```nix
services.silo = {
  enable = true;
  mode = "proxy";
  secretKeyFile = "/run/secrets/silo-master";
  database.urlFile = "/run/secrets/silo-postgres-url";
  redis.urlFile = "/run/secrets/silo-redis-url";
  node = {
    name = "west";
    url = "https://west.internal.example.com";
    publicUrl = "https://west.example.com";
    register = true;
    maxStreams = 20;
  };
};
```

`node.url` identifies this proxy on the core. `node.publicUrl` is the address
clients use. Set `register = true` to let the proxy add itself or create a
matching entry on the core first. Mount any media the proxy reads locally.

Both node types accept `node.name`, `node.url` and `node.group`. Leave a
field unset to let Silo manage it. A proxy can also set `node.maxBandwidthKbps`.

On workers, set `node.hwAccel` and `node.hwDevice` to override the core's
GPU settings. Use `node.downloadArtifactMaxBytes` to limit prepared downloads.
`node.coreSpkiSha256` pins the core's TLS public key for a direct connection.
`node.drainTimeout` gives active jobs up to 600 seconds by default when
the service stops. Set it to zero to skip the wait.
