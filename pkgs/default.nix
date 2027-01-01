{ pkgs }:

let
  silo-ffmpeg = pkgs.callPackage ./silo-ffmpeg/package.nix { };
  silo-server = pkgs.callPackage ./silo-server/package.nix {
    silo-ffmpeg = pkgs.silo-ffmpeg or silo-ffmpeg;
  };
in
{
  inherit silo-ffmpeg silo-server;
  # The upstream silo_node build omits libvips and the embedded web app.
  # Reuse the server's vendored modules, revision flags and FFmpeg wrapper.
  silo-node = silo-server.overrideAttrs (old: {
    pname = "silo-node";
    inherit (silo-server) goModules;
    tags = [ "silo_node" ];
    env = old.env // {
      CGO_ENABLED = 0;
    };
    buildInputs = [ ];
    preConfigure = "";
    installCheckPhase = ''
      runHook preInstallCheck
      if "$out/bin/silo" node-key generate --id 1 >log 2>&1; then
        echo "expected the transcode-only build" >&2
        exit 1
      fi
      grep -F "only as a transcode node" log
      runHook postInstallCheck
    '';
    meta = old.meta // {
      description = "Standalone Silo transcode node";
    };
  });
  silo-jellyfin-web = pkgs.callPackage ./silo-jellyfin-web/package.nix { inherit silo-server; };
}
