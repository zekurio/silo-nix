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
        import ./pkgs { inherit pkgs; }
        // {
          instance = import ./tests/instance.nix {
            inherit pkgs;
            module = self.nixosModules.default;
          };
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
