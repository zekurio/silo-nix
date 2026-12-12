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
  master = secret "test-key-shared-by-core-and-proxy-only";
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

    # Share the backing services over the isolated VM network.
    services.postgresql = {
      enableTCPIP = true;
      authentication = lib.mkBefore "host silo silo 192.168.1.0/24 trust";
    };
    services.redis.servers.silo = {
      port = lib.mkForce 6379;
      bind = "0.0.0.0";
      settings.protected-mode = "no";
    };
    networking.firewall.allowedTCPPorts = [
      5432
      6379
    ];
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
      secretKeyFile = "/etc/master";
      database.urlFile = "/etc/db-url";
      redis.urlFile = "/etc/redis-url";
      node = {
        name = "relay";
        url = "http://relay:8080";
        register = true;
        maxStreams = 5;
      };
    };
    environment.etc = {
      inherit master;
      db-url = secret "postgres://silo@core/silo?sslmode=disable";
      redis-url = secret "redis://core:6379";
    };
  };

  testScript = ''
    import json

    core.start()
    core.wait_until_succeeds("curl -fsS http://localhost:8080/api/v1/health", timeout=600)
    encoder.start()
    relay.start()
    for machine, port in [(encoder, 8081), (relay, 8080)]:
        machine.wait_for_unit("silo.service")
        machine.fail("systemctl cat postgresql.service")
        machine.fail("systemctl cat redis-silo.service")
        machine.fail("test -e /var/lib/silo/secret-key")
        rules = machine.succeed("iptables-save")
        for closed in [8096, 13378, 8094]:
            assert f"--dport {closed}" not in rules, rules
        core.wait_until_succeeds(f"curl -fsS http://{machine.name}:{port}/api/v1/health", timeout=300)

    health = json.loads(core.succeed("curl -fsS http://encoder:8081/api/v1/health"))
    assert health["node_control_version"] > 0 and not health.get("key_rejected"), health
    rows = core.succeed('runuser -u silo -- psql -d silo -tAc "SELECT name, max_jobs, source_access FROM stream_nodes"')
    assert "encoder|2|core" in rows and "relay|5|local" in rows, rows
    encoder.succeed("systemctl restart silo.service")
    core.wait_until_succeeds("curl -fsS http://encoder:8081/api/v1/health", timeout=120)
  '';
}
