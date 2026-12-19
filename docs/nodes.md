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

A proxy connects only to the core with a node key. It needs no PostgreSQL
connection, no Redis connection and no master key.

Create the proxy in Admin > Nodes on the core with its internal URL, public
URL and group, then issue a node key for it there. Put that key in a
root-readable secret file on the proxy host, such as `/run/secrets/proxy`.

```nix
services.silo = {
  enable = true;
  mode = "proxy";
  mediaDirs = [ "/tank/media" ];
  node = {
    coreUrl = "https://media.example.com";
    keyFile = "/run/secrets/proxy";
    maxStreams = 20;
  };
};
```

Mount any media the proxy serves at the paths configured on the core and
grant the `silo` user read access. A proxy takes its name, URL, public URL
and group from Admin > Nodes. It can also declare `node.maxStreams` and
`node.maxBandwidthKbps`. Those caps only lower the limits set on the core
and stay locked in Admin > Nodes while set.

If you are upgrading from an older database-backed proxy, upgrade the core,
transcode nodes and proxies together. Issue each proxy a node key in
Admin > Nodes, switch it to `node.coreUrl` and `node.keyFile`, and remove
`secretKeyFile`, `database.urlFile`, `redis.urlFile`, `node.name`,
`node.url`, `node.group`, `node.publicUrl` and `node.register`.

Both node types accept `node.coreSpkiSha256` to pin the core's TLS public
key on a direct connection.

On transcode workers, `node.name`, `node.url` and `node.group` declare
fields to the core; leave a field unset to let Silo manage it. Set
`node.hwAccel` and `node.hwDevice` to override the core's GPU settings, and
use `node.downloadArtifactMaxBytes` to limit prepared downloads.
`node.drainTimeout` gives active jobs up to 600 seconds by default when
the service stops. Set it to zero to skip the wait.
