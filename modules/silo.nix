{
  config,
  lib,
  pkgs,
  siloPackages,
  ...
}:

let
  cfg = config.services.silo;

  # Upstream's defaults for artwork, the Jellyfin Web install and user
  # databases all sit under this path, so it is not an option.
  stateDir = "/var/lib/silo";
  cacheDir = "/var/cache/silo";
  pluginDir = "${stateDir}/plugins";
  credentialsDir = "/run/credentials/silo.service";
  generatedSecretKey = "${stateDir}/secret-key";

  settingsFormat = pkgs.formats.json { };
  redis = config.services.redis.servers.silo;

  # Peer authentication over the socket: the silo system user is the silo
  # role.
  localDatabaseUrl = "postgres://silo@/silo?host=/run/postgresql&sslmode=disable";

  # A NixOS server has no fonts unless it asks for them, and libass needs
  # some to burn text subtitles into a transcode.
  fontsConf = pkgs.makeFontsConf {
    fontDirectories = cfg.subtitleFonts;
    impureFontDirectories = [ ];
    includes = [ ];
  };

  generateSecretKey = cfg.secretKeyFile == null && !(cfg.environment ? SECRET_KEY_FILE);

  hasHomeMedia = builtins.any (
    dir:
    let
      s = toString dir;
    in
    s == "/home" || lib.hasPrefix "/home/" s || s == "/root" || lib.hasPrefix "/root/" s
  ) cfg.mediaDirs;

  prepare = pkgs.writeShellScript "silo-prepare" ''
    set -eu
    umask 077
    # Whoever can write the plugin cache can replace a plugin's binary and the
    # trust root its signature is checked against.
    ${lib.getExe' pkgs.coreutils "install"} -d -m 0700 ${pluginDir}
    ${lib.optionalString generateSecretKey ''
      if [ ! -s ${generatedSecretKey} ]; then
        ${lib.getExe' pkgs.coreutils "rm"} -f ${generatedSecretKey}.tmp
        ${lib.getExe pkgs.openssl} rand -base64 48 > ${generatedSecretKey}.tmp
        ${lib.getExe' pkgs.coreutils "mv"} ${generatedSecretKey}.tmp ${generatedSecretKey}
      fi
    ''}
  '';

  # Silo's migrations create these. vector and pg_stat_statements need a
  # superuser when they are absent, so creating them here keeps the silo role
  # unprivileged. Only create pg_stat_statements when its library is preloaded,
  # matching upstream's migration: otherwise querying its view fails.
  ensureExtensions = pkgs.writeShellApplication {
    name = "silo-postgresql-extensions";
    runtimeInputs = [ config.services.postgresql.package ];
    text = ''
      psql -d silo -v ON_ERROR_STOP=1 <<'SQL'
        CREATE EXTENSION IF NOT EXISTS vector WITH SCHEMA public;
        CREATE EXTENSION IF NOT EXISTS pg_trgm;
        CREATE EXTENSION IF NOT EXISTS citext;
        DO $$
        BEGIN
          IF EXISTS (
            SELECT 1
            FROM unnest(string_to_array(current_setting('shared_preload_libraries'), ',')) AS lib
            WHERE btrim(lib) = 'pg_stat_statements'
          ) THEN
            CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
          END IF;
        END
        $$;
      SQL
    '';
  };
in
{
  options.services.silo = {
    enable = lib.mkEnableOption "the Silo media server";

    package = lib.mkOption {
      type = lib.types.package;
      default = siloPackages.silo-server;
      defaultText = lib.literalExpression "silo-nix.packages.\${system}.silo-server";
      description = ''
        The Silo package. It carries its own FFmpeg, `silo-ffmpeg`, after
        everything else on the service's `PATH`.
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "Port of the web app and API. Silo listens on every address.";
    };

    jellyfinPort = lib.mkOption {
      type = lib.types.port;
      default = 8096;
      description = "Port of the Jellyfin-compatible API, when it is enabled in Silo's settings.";
    };

    audiobookshelfPort = lib.mkOption {
      type = lib.types.port;
      default = 13378;
      description = "Port of the Audiobookshelf-compatible API, when it is enabled in Silo's settings.";
    };

    directUdpPort = lib.mkOption {
      type = lib.types.port;
      default = 8094;
      description = "UDP port for Silo's direct connections.";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Open {option}`port`, {option}`jellyfinPort`, {option}`audiobookshelfPort`
        (TCP) and {option}`directUdpPort` (UDP) in the firewall. Leave it off
        when a reverse proxy on this host is the only client.
      '';
    };

    secretKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = "/run/secrets/silo-secret-key";
      description = ''
        File holding `SECRET_KEY`, the key Silo encrypts stored credentials
        and backups with, at least 32 characters. systemd passes it to the
        service as a credential, so only root needs to read it.

        When this is null the service generates a key on its first start and
        keeps it in {file}`${generatedSecretKey}`. A backup is only readable
        with the key of the server that took it, so back the key up too.
      '';
    };

    settings = lib.mkOption {
      inherit (settingsFormat) type;
      default = { };
      example = lib.literalExpression ''
        {
          apiVersion = 1;
          plugins."silo.auth.oidc".config.connection = {
            issuer_url = "https://id.example.com";
            client_id = "silo";
            client_secret.fromFile = "/run/credentials/silo.service/oidc-client-secret";
          };
        }
      '';
      description = ''
        Silo's deployment document, passed as `SILO_CONFIG_FILE`. It declares
        plugins and their configuration, which Silo applies on every start.
        The file lands in the Nix store, so give a secret as
        `{ fromFile = "<path>"; }` and never inline. See
        <https://github.com/Silo-Server/silo-server/blob/main/contracts/plugins/provisioning/v1/schema.json>.
      '';
    };

    environment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        SILO_PUBLIC_URL = "https://media.example.com";
        SILO_HW_ACCEL = "auto";
      };
      description = ''
        Extra environment variables. A `SILO_*` setting given here is stored
        on every start and becomes read-only in the admin UI. These win over
        the variables this module sets.
      '';
    };

    environmentFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "Files of `KEY=value` lines for variables that must stay out of the Nix store.";
    };

    credentials = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      example = {
        oidc-client-secret = "/run/secrets/silo-oidc-client-secret";
      };
      description = ''
        Secret files to pass to the service as systemd credentials. Silo
        reads each at {file}`${credentialsDir}/<name>`, whoever owns the
        original. Use these paths in {option}`settings` and in `*_FILE`
        variables.
      '';
    };

    mediaDirs = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      example = [ "/tank/media" ];
      description = ''
        Directories holding the libraries. The service waits for their
        mounts: Silo marks every file missing when it scans a library that is
        not mounted. The `silo` user needs read access to them, for example
        through `users.users.silo.extraGroups`.
      '';
    };

    allowMediaWrites = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Let Silo write to {option}`mediaDirs`, which it needs to delete media
        or save metadata next to it. The service otherwise sees them
        read-only.
      '';
    };

    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      example = lib.literalExpression "[ pkgs.git pkgs.nodejs_24 ]";
      description = ''
        Packages to put on the service's `PATH`, ahead of the FFmpeg that
        {option}`package` carries. Silo's Jellyfin Web installer needs `git`
        and `npm`.
      '';
    };

    subtitleFonts = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [
        pkgs.noto-fonts
        pkgs.noto-fonts-cjk-sans
      ];
      defaultText = lib.literalExpression "[ pkgs.noto-fonts pkgs.noto-fonts-cjk-sans ]";
      description = "Fonts FFmpeg renders text subtitles with when it burns them into a transcode.";
    };

    database.createLocally = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Create a `silo` database and role in this host's PostgreSQL, with the
        extensions Silo needs, and connect to it over the Unix socket. When
        false, give `DATABASE_URL` through {option}`environmentFiles`, or
        `DATABASE_URL_FILE` through {option}`environment`.
      '';
    };

    redis.createLocally = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Run a Redis server for Silo, reached over a Unix socket. When false,
        give `REDIS_URL` or `REDIS_URL_FILE` yourself. Silo starts without
        Redis, but Watch Party rooms need it.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.allowMediaWrites -> cfg.mediaDirs != [ ];
        message = "services.silo.allowMediaWrites needs services.silo.mediaDirs.";
      }
      {
        assertion = cfg.secretKeyFile != null -> !(cfg.credentials ? secret-key);
        message = "services.silo.credentials.secret-key conflicts with services.silo.secretKeyFile.";
      }
      {
        assertion = !(cfg.environment ? SECRET_KEY);
        message = "Set services.silo.secretKeyFile instead of services.silo.environment.SECRET_KEY, which puts the key in the Nix store and conflicts with SECRET_KEY_FILE.";
      }
      {
        assertion = cfg.secretKeyFile != null -> !(cfg.environment ? SECRET_KEY_FILE);
        message = "Set either services.silo.secretKeyFile or services.silo.environment.SECRET_KEY_FILE, not both.";
      }
      {
        assertion =
          cfg.settings != { }
          -> !(
            cfg.environment ? SILO_CONFIG
            || cfg.environment ? SILO_CONFIG_FILE
            || cfg.environment ? SILO_PLUGINS
            || cfg.environment ? SILO_PLUGINS_FILE
          );
        message = "services.silo.settings sets SILO_CONFIG_FILE and cannot be combined with SILO_CONFIG, SILO_CONFIG_FILE, SILO_PLUGINS, or SILO_PLUGINS_FILE in services.silo.environment.";
      }
    ];

    users.groups.silo = { };
    users.users.silo = {
      isSystemUser = true;
      group = "silo";
      home = stateDir;
      description = "Silo media server";
    };

    services.postgresql = lib.mkIf cfg.database.createLocally {
      enable = true;
      extensions = ps: [ ps.pgvector ];
      settings.shared_preload_libraries = "pg_stat_statements";
      ensureDatabases = [ "silo" ];
      ensureUsers = [
        {
          name = "silo";
          ensureDBOwnership = true;
        }
      ];
    };

    systemd.services.silo-postgresql-extensions = lib.mkIf cfg.database.createLocally {
      description = "PostgreSQL extensions for Silo";
      partOf = [ "postgresql.service" ];
      requires = [ "postgresql-setup.service" ];
      after = [ "postgresql-setup.service" ];
      before = [ "silo.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = "postgres";
        ExecStart = lib.getExe ensureExtensions;
      };
    };

    services.redis.servers.silo = lib.mkIf cfg.redis.createLocally {
      enable = true;
      # Unix socket only.
      port = 0;
      # Playback sessions revoked before a crash must stay revoked after it.
      appendOnly = lib.mkDefault true;
    };

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [
        cfg.port
        cfg.jellyfinPort
        cfg.audiobookshelfPort
      ];
      allowedUDPPorts = [ cfg.directUdpPort ];
    };

    systemd.services.silo =
      let
        backing =
          lib.optionals cfg.database.createLocally [
            "postgresql.service"
            "silo-postgresql-extensions.service"
          ]
          ++ lib.optional cfg.redis.createLocally "redis-silo.service";
      in
      {
        description = "Silo media server";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        requires = backing;
        after = [ "network-online.target" ] ++ backing;
        unitConfig.RequiresMountsFor = cfg.mediaDirs;

        # Backups run pg_dump and pg_restore, which must be at least as new as
        # the database server. Keep pkgs.postgresql as a fallback for external
        # databases; extraPackages comes first when another major is needed.
        # Include nvidia-smi when NVIDIA drivers are enabled on the host.
        path =
          cfg.extraPackages
          ++ [
            (if cfg.database.createLocally then config.services.postgresql.package else pkgs.postgresql)
          ]
          ++ lib.optional (
            config.hardware.nvidia.enabled && config.hardware.nvidia.package ? bin
          ) config.hardware.nvidia.package.bin;

        environment = {
          PORT = toString cfg.port;
          JF_PORT = toString cfg.jellyfinPort;
          ABS_PORT = toString cfg.audiobookshelfPort;
          SILO_NET_DIRECT_UDP_PORT = toString cfg.directUdpPort;
          HOME = stateDir;
          SECRET_KEY_FILE =
            if cfg.secretKeyFile == null then generatedSecretKey else "${credentialsDir}/secret-key";
          SILO_PLUGIN_CACHE_DIR = pluginDir;
          SILO_TRANSCODE_DIR = "${cacheDir}/transcode";
          SILO_DOWNLOAD_ARTIFACT_DIR = "${cacheDir}/download-artifacts";
          FONTCONFIG_FILE = fontsConf;
        }
        // lib.optionalAttrs cfg.database.createLocally { DATABASE_URL = localDatabaseUrl; }
        // lib.optionalAttrs cfg.redis.createLocally { REDIS_URL = "unix://${redis.unixSocket}"; }
        // lib.optionalAttrs (cfg.settings != { }) {
          SILO_CONFIG_FILE = settingsFormat.generate "silo-deployment.json" cfg.settings;
        }
        // cfg.environment;

        serviceConfig = {
          User = "silo";
          Group = "silo";
          # The GPU's render node, and the Redis socket.
          SupplementaryGroups = [
            "render"
            "video"
          ]
          ++ lib.optional cfg.redis.createLocally redis.group;

          StateDirectory = "silo";
          StateDirectoryMode = "0750";
          CacheDirectory = "silo";
          CacheDirectoryMode = "0750";
          # Silo reads a .env file from its working directory.
          WorkingDirectory = stateDir;
          UMask = "0027";

          EnvironmentFile = cfg.environmentFiles;
          LoadCredential =
            lib.optional (cfg.secretKeyFile != null) "secret-key:${cfg.secretKeyFile}"
            ++ lib.mapAttrsToList (name: path: "${name}:${path}") cfg.credentials;

          ExecStartPre = prepare;
          ExecStart = lib.getExe cfg.package;
          # The restart button in the admin UI exits cleanly.
          Restart = "always";
          RestartSec = 5;
          # Silo drains requests and playback sessions for up to about 110
          # seconds after its shutdown delay.
          TimeoutStopSec = 120;

          # No device restrictions: hardware transcoding opens the GPU.
          CapabilityBoundingSet = "";
          LockPersonality = true;
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome =
            if !hasHomeMedia then
              true
            else if cfg.allowMediaWrites then
              false
            else
              "read-only";
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectProc = "invisible";
          ProtectSystem = "strict";
          ReadWritePaths = lib.optionals cfg.allowMediaWrites cfg.mediaDirs;
          RemoveIPC = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_NETLINK"
            "AF_UNIX"
          ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
          ];
        };
      };
  };
}
