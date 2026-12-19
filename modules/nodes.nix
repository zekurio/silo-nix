{
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib) mkOption types;
  cfg = config.services.silo;
  inherit (cfg) node;
  transcode = cfg.mode == "transcode";
  proxy = cfg.mode == "proxy";
  remote = proxy || transcode;
  url = types.strMatching "https?://[^/[:space:]]+[^[:space:]]*";
  count = types.ints.between 0 2147483647;
  optional =
    type: description:
    mkOption {
      type = types.nullOr type;
      default = null;
      inherit description;
    };

  # Node names may contain spaces and punctuation. Credential IDs must not.
  keyName = name: "transcode-${builtins.hashString "sha256" name}";
  declaration = (pkgs.formats.json { }).generate "silo-transcode-nodes.json" {
    apiVersion = 1;
    nodes = lib.mapAttrs (name: entry: {
      inherit (entry) url;
      key.fromFile = "/run/credentials/silo.service/${keyName name}";
    }) cfg.transcodeNodes;
  };
  declared = lib.filterAttrs (_: value: value != null);
  sharedEnv = declared {
    SILO_CORE_URL = node.coreUrl;
    SILO_CORE_SPKI_SHA256 = node.coreSpkiSha256;
  };
  transcodeEnv = declared {
    SILO_NODE_NAME = node.name;
    SILO_NODE_URL = node.url;
    SILO_NODE_GROUP = node.group;
    SILO_NODE_DRAIN_TIMEOUT = node.drainTimeout;
    SILO_NODE_HW_ACCEL = node.hwAccel;
    SILO_NODE_HW_DEVICE = node.hwDevice;
    SILO_NODE_DOWNLOAD_ARTIFACT_MAX_BYTES = node.downloadArtifactMaxBytes;
    SILO_NODE_SOURCE_ACCESS = node.sourceAccess;
    SILO_NODE_MAX_TRANSCODES = node.maxTranscodes;
  };
  proxyEnv = declared {
    SILO_NODE_MAX_BANDWIDTH_KBPS = node.maxBandwidthKbps;
    SILO_NODE_MAX_STREAMS = node.maxStreams;
  };
in
{
  imports = [
    (lib.mkRemovedOptionModule [ "services" "silo" "node" "register" ] ''
      Silo proxy nodes no longer self-register through the database. Create the
      proxy in Admin > Nodes, issue a node key there, and set
      services.silo.node.coreUrl and services.silo.node.keyFile instead.
    '')
    (lib.mkRemovedOptionModule [ "services" "silo" "node" "publicUrl" ] ''
      Silo proxy nodes no longer declare their public URL from the environment.
      Set the proxy's public URL in Admin > Nodes instead.
    '')
  ];

  options.services.silo = {
    mode = mkOption {
      type = types.enum [
        "integrated"
        "api"
        "frontend"
        "proxy"
        "transcode"
      ];
      default = cfg.environment.MODE or "integrated";
      defaultText = lib.literalExpression ''environment.MODE or "integrated"'';
      description = "Silo process mode. Proxy and transcode nodes connect only to the core with their own node keys.";
    };

    transcodeNodes =
      optional
        (types.attrsOf (
          types.submodule {
            options = {
              url = mkOption {
                type = url;
                description = "Address the core and proxies use to reach this node.";
              };
              keyFile = mkOption {
                type = types.externalPath;
                description = "Runtime file containing the node key generated for this ID.";
              };
            };
          }
        ))
        ''
          Transcode nodes to provision on an integrated or API server. Each key
          encodes its node ID. Null leaves existing declarations alone. An empty
          set releases all deployment-managed nodes.
        '';

    node = {
      coreUrl = optional url "Core URL the proxy or transcode node connects to.";
      coreSpkiSha256 = optional types.nonEmptyStr "TLS public key pin for a proxy or transcode node connecting directly to the core.";
      drainTimeout = optional count "Seconds to let active transcodes finish on shutdown. Silo defaults to 600. Zero stops immediately.";
      hwAccel = optional types.nonEmptyStr "Hardware acceleration method to declare on this transcode node.";
      hwDevice = optional types.nonEmptyStr "GPU device to declare on this transcode node.";
      downloadArtifactMaxBytes = optional types.ints.unsigned "Storage budget for prepared downloads on this transcode node, in bytes.";
      keyFile = optional types.externalPath "Runtime file containing this proxy or transcode node's key.";
      name = optional types.nonEmptyStr "Name this transcode node declares to the core.";
      url = optional url "URL this transcode node declares to the core.";
      group = optional types.nonEmptyStr "Node group this transcode node declares for stream placement.";
      maxBandwidthKbps = optional count "Maximum proxy bandwidth in kilobits per second. Can only lower the cap configured on the core.";
      maxStreams = optional count "Maximum concurrent streams on this proxy. Can only lower the cap configured on the core.";
      maxTranscodes = optional count "Maximum concurrent jobs on this transcode node.";
      sourceAccess =
        optional
          (types.enum [
            "local"
            "core"
          ])
          ''
            Read media from local mounts or request the bytes from the core.
            Null keeps the core's setting.
          '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = (cfg.environment.MODE or cfg.mode) == cfg.mode;
        message = "services.silo.mode and services.silo.environment.MODE disagree.";
      }
      {
        assertion =
          cfg.transcodeNodes != null
          ->
            lib.elem cfg.mode [
              "integrated"
              "api"
            ]
            && !(cfg.environment ? SILO_TRANSCODE_NODES || cfg.environment ? SILO_TRANSCODE_NODES_FILE);
        message = "services.silo.transcodeNodes needs an integrated or API server and supplies SILO_TRANSCODE_NODES_FILE itself.";
      }
      {
        assertion = !remote || (node.coreUrl != null && node.keyFile != null);
        message = "Set services.silo.node.coreUrl and services.silo.node.keyFile for a ${cfg.mode} node.";
      }
      {
        assertion = remote || (node.keyFile == null && sharedEnv == { });
        message = "services.silo.node.coreUrl, coreSpkiSha256 and keyFile apply only to proxy and transcode nodes.";
      }
      {
        assertion = transcode || transcodeEnv == { };
        message = "Transcode node options (name, url, group, drainTimeout, hwAccel, hwDevice, downloadArtifactMaxBytes, sourceAccess, maxTranscodes) require services.silo.mode = \"transcode\". Proxies take name, URL, public URL and group from Admin > Nodes.";
      }
      {
        assertion = proxy || proxyEnv == { };
        message = "services.silo.node.maxStreams and services.silo.node.maxBandwidthKbps require services.silo.mode = \"proxy\".";
      }
      {
        assertion = !(cfg.environment ? SILO_NODE_KEY);
        message = "Use services.silo.node.keyFile to keep the node key out of the Nix store.";
      }
      {
        assertion = !(cfg.environment ? SILO_NODE_KEY_FILE);
        message = "Use services.silo.node.keyFile instead of services.silo.environment.SILO_NODE_KEY_FILE.";
      }
    ];

    services.silo.credentials = lib.mkMerge [
      (lib.mkIf (node.keyFile != null) { node-key = node.keyFile; })
      (lib.optionalAttrs (cfg.transcodeNodes != null) (
        lib.mapAttrs' (name: entry: lib.nameValuePair (keyName name) entry.keyFile) cfg.transcodeNodes
      ))
    ];

    systemd.services.silo.environment = {
      MODE = cfg.mode;
    }
    // lib.mapAttrs (_: toString) (sharedEnv // transcodeEnv // proxyEnv)
    // lib.optionalAttrs remote { SILO_NODE_KEY_FILE = "/run/credentials/silo.service/node-key"; }
    // lib.optionalAttrs (cfg.transcodeNodes != null) { SILO_TRANSCODE_NODES_FILE = declaration; };
  };
}
