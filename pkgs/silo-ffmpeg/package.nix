{
  lib,
  fetchFromGitHub,
  jellyfin-ffmpeg,
  nv-codec-headers-12,
  nv-codec-headers-13,
  python3,
}:

let
  # update.sh writes this pin.
  release = lib.importJSON ./release.json;
  inherit (release) version;

  # Silo's filters only. Upstream builds them into jellyfin-ffmpeg, and
  # UPSTREAM.env in this source names the jellyfin-ffmpeg release they target.
  overlay = fetchFromGitHub {
    owner = "Silo-Server";
    repo = "silo-ffmpeg";
    tag = "v${version}";
    inherit (release) hash;
  };
in
jellyfin-ffmpeg.overrideAttrs (old: {
  pname = "silo-ffmpeg";
  inherit version;
  # jellyfin-ffmpeg passes its version to the FFmpeg builder to select the
  # ABI. This one only renames the result.
  __intentionallyOverridingVersion = true;

  nativeBuildInputs = old.nativeBuildInputs ++ [ python3 ];

  # silo_subtitles_cuda calls cuMemHostAlloc and cuMemFreeHost, which
  # nv-codec-headers has declared since version 13.
  buildInputs = map (
    input: if input == nv-codec-headers-12 then nv-codec-headers-13 else input
  ) old.buildInputs;

  configureFlags = lib.remove "--extra-version=Jellyfin" old.configureFlags ++ [
    "--extra-version=Silo-${version}"
  ];

  # The overlay edits files that the Jellyfin patches create, so it goes after
  # them.
  postPatch = ''
    ${old.postPatch}

    upstream=$(sed -n 's/^JELLYFIN_FFMPEG_TAG=v//p' ${overlay}/UPSTREAM.env)
    if [ "$upstream" != ${lib.escapeShellArg jellyfin-ffmpeg.version} ]; then
      echo "silo-ffmpeg ${version} targets jellyfin-ffmpeg $upstream," \
        "but nixpkgs has ${jellyfin-ffmpeg.version}" >&2
      exit 1
    fi

    cp -r --no-preserve=mode ${overlay} silo-overlay
    bash silo-overlay/scripts/apply-overlay.sh "$PWD"
    rm -r silo-overlay
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    filters=$($bin/bin/ffmpeg -hide_banner -filters)
    for filter in silo_tonemap silo_tonemap_opencl; do
      grep -qw "$filter" <<<"$filters"
    done
    runHook postInstallCheck
  '';

  passthru = old.passthru // {
    inherit overlay;
  };

  meta = old.meta // {
    description = "FFmpeg for Silo: jellyfin-ffmpeg with Silo's HDR tone-mapping and GPU subtitle filters";
    homepage = "https://github.com/Silo-Server/silo-ffmpeg";
    changelog = "https://github.com/Silo-Server/silo-ffmpeg/releases/tag/v${version}";
    maintainers = [ ];
  };
})
