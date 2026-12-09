{ pkgs }:

rec {
  silo-ffmpeg = pkgs.callPackage ./silo-ffmpeg/package.nix { };
  silo-server = pkgs.callPackage ./silo-server/package.nix { inherit silo-ffmpeg; };
}
