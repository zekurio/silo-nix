# Two servers, each whole on one host. `server` uses Silo's default preloads and
# generates its secret key. `declared` is given its key, a credential and a
# deployment document, the way a host with a secrets manager sets it up.
{ pkgs, module }:

let
  vm = {
    memorySize = 3072;
    cores = 2;
    diskSize = 4096;
  };
in
pkgs.testers.runNixOSTest {
  name = "silo-instance";

  nodes.server = {
    imports = [ module ];
    virtualisation = vm;

    services.postgresql.settings.shared_preload_libraries = [ "auto_explain" ];
    services.silo = {
      enable = true;
      mediaDirs = [ "/srv/media" ];
    };

    systemd.tmpfiles.rules = [ "d /srv/media 0755 root root -" ];
    environment.systemPackages = [ pkgs.curl ];
  };

  nodes.declared = {
    # Importing the module twice verifies flake-level deduplication.
    imports = [
      module
      module
    ];
    virtualisation = vm;

    services.postgresql.settings.shared_preload_libraries = "auto_explain";
    services.silo = {
      enable = true;
      database.preloadPgStatStatements = false;
      port = 8090;
      jellyfinWeb.enable = true;
      directUdpPort = 8095;
      openFirewall = true;
      secretKeyFile = "/etc/silo-test/secret-key";
      credentials.example = "/etc/silo-test/example";
      settings.apiVersion = 1;
      environment.SILO_PUBLIC_URL = "https://media.example.test";
    };

    # Readable by root only, as a secrets manager leaves them.
    environment.etc = {
      "silo-test/secret-key" = {
        text = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
        mode = "0400";
      };
      "silo-test/example" = {
        text = "example";
        mode = "0400";
      };
    };
    environment.systemPackages = [ pkgs.curl ];
  };

  testScript =
    { nodes, ... }:
    let
      inherit (nodes.server.services.silo) package;
      port = toString nodes.server.services.silo.port;
      web = nodes.declared.services.silo.jellyfinWeb.package;
      declaredPort = toString nodes.declared.services.silo.port;
    in
    ''
      def healthy(machine, port, timeout=600):
          # Migrations run before the listener opens.
          machine.wait_until_succeeds(f"curl -fsS http://127.0.0.1:{port}/api/v1/health", timeout=timeout)

      def environ(machine):
          pid = machine.succeed("systemctl show -P MainPID silo.service").strip()
          return machine.succeed(f"tr '\\0' '\\n' < /proc/{pid}/environ")

      def no_startup_errors(machine):
          # The test network has no internet, so lookups of metadata hosts fail.
          machine.fail("journalctl -b -u silo.service | grep -E 'level=ERROR|panic:' | grep -v 'no such host'")

      start_all()

      with subtest("backing services"):
          for unit in ["postgresql.service", "silo-postgresql-extensions.service", "redis-silo.service"]:
              server.wait_for_unit(unit)

      with subtest("server"):
          server.wait_for_unit("silo.service")
          healthy(server, ${port})
          server.succeed("curl -fsS http://127.0.0.1:${port}/ | grep -qi '<html'")

      with subtest("generated secret key"):
          server.succeed("test \"$(stat -c '%a %U' /var/lib/silo/secret-key)\" = '600 silo'")
          key = server.succeed("cat /var/lib/silo/secret-key")
          assert len(key.strip()) >= 32, "the generated key is too short"
          server.succeed("systemctl restart silo.service")
          healthy(server, ${port}, timeout=300)
          assert key == server.succeed("cat /var/lib/silo/secret-key"), "the key changed on restart"

      show_preloads = "runuser -u postgres -- psql -d silo -tAc 'SHOW shared_preload_libraries'"
      list_extensions = "runuser -u silo -- psql -d silo -tAc 'SELECT extname FROM pg_extension'"

      with subtest("database"):
          assert server.succeed(show_preloads).strip() == "auto_explain,pg_stat_statements"
          extensions = server.succeed(list_extensions).splitlines()
          for extension in ["vector", "pg_trgm", "citext", "pg_stat_statements"]:
              assert extension in extensions, f"{extension} is missing: {extensions}"
          # pg_stat_statements only works when its library is preloaded.
          server.succeed("runuser -u postgres -- psql -d silo -tAc 'SELECT count(*) FROM pg_stat_statements'")
          # The silo role runs its migrations without being a superuser.
          server.succeed("runuser -u silo -- psql -d silo -tAc 'SELECT rolsuper FROM pg_roles WHERE rolname = current_user' | grep -qx f")

      with subtest("the service finds its tools"):
          env = environ(server)
          path = [line for line in env.splitlines() if line.startswith("PATH=")][0]
          assert "silo-ffmpeg" in path, path
          assert "postgresql" in path, path
          assert "SILO_NET_DIRECT_UDP_PORT=8094" in env, env

      with subtest("state stays private"):
          server.succeed("test \"$(stat -c '%a %U' /var/lib/silo)\" = '750 silo'")
          server.succeed("test \"$(stat -c '%a %U' /var/lib/silo/plugins)\" = '700 silo'")

      with subtest("silo-ffmpeg tone-maps with Silo's filter"):
          ffmpeg = "${package.ffmpeg}/bin/ffmpeg -hide_banner -loglevel error"
          server.succeed(
              f"{ffmpeg} -f lavfi -i testsrc2=size=320x180:rate=24:duration=1 "
              "-vf format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc,"
              "silo_tonemap,format=yuv420p -c:v libx264 /tmp/sdr.mkv"
          )
          server.succeed("test -s /tmp/sdr.mkv")

      no_startup_errors(server)

      with subtest("host-managed preload libraries"):
          declared.wait_for_unit("silo.service")
          healthy(declared, ${declaredPort})
          assert declared.succeed(show_preloads).strip() == "auto_explain"
          assert "pg_stat_statements" not in declared.succeed(list_extensions).splitlines()

      with subtest("declared secrets and settings"):
          env = environ(declared)
          assert "SECRET_KEY_FILE=/run/credentials/silo.service/secret-key" in env, env
          assert "SILO_CONFIG_FILE=/nix/store/" in env, env
          assert "SILO_PUBLIC_URL=https://media.example.test" in env, env
          assert "SILO_NET_DIRECT_UDP_PORT=8095" in env, env
          # openFirewall opens TCP listeners and the direct UDP port.
          rules = declared.succeed("iptables-save")
          for tcp_port in ["8090", "8096", "13378"]:
              assert f"--dport {tcp_port}" in rules, rules
          assert "-p udp -m udp --dport 8095" in rules, rules
          # No key is generated when one is given.
          declared.fail("test -e /var/lib/silo/secret-key")
          # systemd hands the root-only files to the service.
          declared.succeed("test \"$(stat -c %U /etc/silo-test/example)\" = root")
          declared.succeed("test -s /run/credentials/silo.service/example")
          no_startup_errors(declared)

      with subtest("Jellyfin Web is available offline and private to the service mount"):
          declared.succeed("curl -fsS http://127.0.0.1:8096/web/ | cmp - ${web}/current/index.html")
          declared.succeed("curl -fsS http://127.0.0.1:8096/web/SILO-JELLYFIN-WEB.json | cmp - ${web}/current/SILO-JELLYFIN-WEB.json")
          declared.fail("test -e /var/lib/silo/compat/jellyfin-web/current/index.html")
          declared.succeed("systemctl restart silo.service")
          healthy(declared, ${declaredPort}, timeout=300)
          declared.succeed("curl -fsS http://127.0.0.1:8096/web/ | cmp - ${web}/current/index.html")
    '';
}
