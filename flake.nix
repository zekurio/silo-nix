{
  description = "Silo media server for Nix: packages and a NixOS module";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      overlays.default = final: _prev: import ./pkgs { pkgs = final; };

      packages = forAllSystems (
        pkgs:
        let
          packages = import ./pkgs { inherit pkgs; };
        in
        packages // { default = packages.silo-server; }
      );

      apps = forAllSystems (
        pkgs:
        let
          packages = self.packages.${pkgs.stdenv.hostPlatform.system};
          app = package: name: {
            type = "app";
            program = lib.getExe' package name;
            meta.description = package.meta.description;
          };
        in
        {
          default = app packages.silo-server "silo";
          silo-node = {
            type = "app";
            program = toString (
              pkgs.writeShellScript "silo-node" ''
                export MODE=transcode
                exec ${lib.getExe packages.silo-node} "$@"
              ''
            );
            meta.description = packages.silo-node.meta.description;
          };
          ffmpeg = app packages.silo-ffmpeg "ffmpeg";
          ffprobe = app packages.silo-ffmpeg "ffprobe";
        }
      );

      nixosModules.default = {
        key = "silo-nix:nixosModules.default";
        imports = [
          ./modules/silo.nix
          (
            { pkgs, ... }:
            {
              # The packages the service options default to, built with this
              # flake's nixpkgs.
              _module.args.siloPackages = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system};
            }
          )
        ];
      };

      checks = forAllSystems (
        pkgs:
        let
          packages = import ./pkgs { inherit pkgs; };
        in
        packages
        // {
          jellyfin-web-status = pkgs.runCommand "silo-jellyfin-web-status" { } ''
            ${lib.getExe packages.silo-server} compat-web status \
              --dir ${packages.silo-jellyfin-web} > "$out"
            ${lib.getExe pkgs.jq} -e '
              .web_state == "installed" and .installed_version == .pinned_version
              and .license_present and .provenance_present' "$out"
          '';
          nodes = import ./tests/nodes.nix {
            inherit pkgs;
            module = self.nixosModules.default;
          };
          instance = import ./tests/instance.nix {
            inherit pkgs;
            module = self.nixosModules.default;
          };
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
