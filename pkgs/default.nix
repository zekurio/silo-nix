{ pkgs }:

let
  silo-ffmpeg = pkgs.callPackage ./silo-ffmpeg/package.nix { };
  silo-server = pkgs.callPackage ./silo-server/package.nix {
    silo-ffmpeg = pkgs.silo-ffmpeg or silo-ffmpeg;
  };
in
{
  inherit silo-ffmpeg silo-server;
}
