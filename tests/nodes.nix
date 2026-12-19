{ pkgs, module }:

let
  common = {
    imports = [ module ];
    virtualisation = {
      memorySize = 1536;
      cores = 2;
    };
    services.silo = {
      enable = true;
      openFirewall = true;
    };
    environment.systemPackages = [ pkgs.curl ];
  };
  # Fixtures only. Real deployments supply these files outside the store.
  secret = text: {
    inherit text;
    mode = "0400";
  };
  master = secret "test-key-for-core-api-server-only";
  worker = secret "snk1_17_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
in
pkgs.testers.runNixOSTest {
  name = "silo-nodes";

  nodes.core = { lib, ... }: {
    imports = [ common ];
    virtualisation.memorySize = lib.mkForce 3072;
    virtualisation.diskSize = 4096;
    services.silo = {
      mode = "api";
      secretKeyFile = "/etc/master";
      transcodeNodes.encoder = {
        url = "http://encoder:8081";
        keyFile = "/etc/worker";
      };
    };
    environment.etc = { inherit master worker; };
  };

  nodes.encoder = {
    imports = [ common ];
    services.silo = {
      mode = "transcode";
      port = 8081;
      node = {
        coreUrl = "http://core:8080";
        keyFile = "/etc/worker";
        sourceAccess = "core";
        maxTranscodes = 2;
      };
    };
    environment.etc = { inherit worker; };
  };

  nodes.relay = {
    imports = [ common ];
    services.silo = {
      mode = "proxy";
      node = {
        coreUrl = "http://core:8080";
        keyFile = "/run/silo-proxy-key";
        maxStreams = 5;
      };
    };
  };

  testScript = ''
    import json
    import shlex

    def api(method, path, payload=None, token=None):
        cmd = ["curl", "-fsS", "-X", method]
        if token is not None:
            cmd += ["-H", f"Authorization: Bearer {token}"]
        if payload is not None:
            cmd += ["-H", "Content-Type: application/json", "-d", json.dumps(payload)]
        cmd.append(f"http://localhost:8080{path}")
        return json.loads(core.succeed(shlex.join(cmd)))

    core.start()
    core.wait_until_succeeds("curl -fsS http://localhost:8080/api/v1/health", timeout=600)

    # Create the initial owner account, register the proxy row and issue its key.
    setup = api("POST", "/api/v2/auth/setup", {
        "username": "admin",
        "email": "admin@example.com",
        "password": "correct horse battery staple",
    })
    token = setup["access_token"]
    proxy_node = api("POST", "/api/v2/admin/nodes", {
        "name": "relay",
        "type": "proxy",
        "url": "http://relay:8080",
        "public_url": "http://relay:8080",
        "max_jobs": 10,
    }, token=token)
    relay_key = api("POST", f"/api/v2/admin/nodes/{proxy_node['id']}/key", token=token)["node_key"]

    encoder.start()
    relay.start()
    relay.succeed(f"install -m 0400 /dev/null /run/silo-proxy-key && printf '%s\\n' {shlex.quote(relay_key)} > /run/silo-proxy-key")
    relay.succeed("systemctl reset-failed silo.service; systemctl restart silo.service")

    for machine, port in [(encoder, 8081), (relay, 8080)]:
        machine.wait_for_unit("silo.service")
        machine.fail("systemctl cat postgresql.service")
        machine.fail("systemctl cat redis-silo.service")
        machine.fail("test -e /var/lib/silo/secret-key")
        machine.fail("test -d /var/lib/silo/plugins")
        rules = machine.succeed("iptables-save")
        for closed in [8096, 13378, 8094]:
            assert f"--dport {closed}" not in rules, rules
        core.wait_until_succeeds(f"curl -fsS http://{machine.name}:{port}/api/v1/health", timeout=300)

    encoder_health = json.loads(core.succeed("curl -fsS http://encoder:8081/api/v1/health"))
    assert encoder_health["node_control_version"] > 0 and not encoder_health.get("key_rejected"), encoder_health

    relay_health = json.loads(core.succeed("curl -fsS http://relay:8080/api/v1/health"))
    assert relay_health.get("node_key_auth") is True and not relay_health.get("key_rejected"), relay_health
    relay.fail("journalctl -b -u silo.service | grep 'a proxy ignores these variables'")

    rows = core.succeed('runuser -u silo -- psql -d silo -tAc "SELECT name, type, max_jobs, source_access, array_to_string(env_managed, \',\') FROM stream_nodes"')
    assert "encoder|transcode|2|core|" in rows, rows
    assert "relay|proxy|5|local|max_jobs" in rows, rows

    for machine, port in [(encoder, 8081), (relay, 8080)]:
        machine.succeed("systemctl restart silo.service")
        core.wait_until_succeeds(f"curl -fsS http://{machine.name}:{port}/api/v1/health", timeout=120)
  '';
}
