{
  lib,
  stdenv,
  fetchFromGitHub,
  ffmpeg_8-headless,
  jellyfin-ffmpeg,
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

  # nixpkgs' jellyfin-ffmpeg wraps ffmpeg_8-full, which pulls in desktop audio
  # and GUI stacks (OpenAL/PipeWire/GStreamer, PulseAudio, X11, Flite, etc.).
  # Start from ffmpeg_8-headless instead and turn on the extra libraries
  # upstream's silo-ffmpeg build enables.
  baseFfmpeg = jellyfin-ffmpeg.override {
    ffmpeg_8-full = ffmpeg_8-headless.override {
      withChromaprint = true;
      withCuda = true;
      withPlacebo = true;
      withShaderc = true;
      withVpl = stdenv.hostPlatform.isx86_64;
      withAlsa = false;
      withHtmlDoc = false;
      withManPages = false;
      withPodDoc = false;
      withTxtDoc = false;
    };
  };
in
baseFfmpeg.overrideAttrs (old: {
  pname = "silo-ffmpeg";
  inherit version;
  # jellyfin-ffmpeg passes its version to the FFmpeg builder to select the
  # ABI. This one only renames the result.
  __intentionallyOverridingVersion = true;

  nativeBuildInputs = old.nativeBuildInputs ++ [ python3 ];

  # silo_subtitles_cuda calls cuMemHostAlloc and cuMemFreeHost, which
  # nv-codec-headers has declared since version 13.
  buildInputs = map (
    input:
    if
      lib.isDerivation input
      && lib.getName input == "nv-codec-headers"
      && lib.versionOlder (lib.getVersion input) "13"
    then
      nv-codec-headers-13
    else
      input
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
    for filter in \
      silo_tonemap \
      silo_tonemap_cuda \
      silo_tonemap_opencl \
      silo_subtitles_cuda \
      tonemapx \
      tonemap_cuda \
      tonemap_opencl \
      scale_opencl \
      overlay_opencl \
      scale_cuda \
      overlay_cuda \
      subtitles \
      zscale
    do
      grep -qw "$filter" <<<"$filters"
    done

    $bin/bin/ffmpeg -hide_banner -h filter=silo_subtitles_cuda | grep -q "stream_index"
    $bin/bin/ffmpeg -hide_banner -h filter=silo_subtitles_cuda | grep -q "charenc"

    # Run upstream's FFmpeg-linked HDR color science and option validation tests.
    "$CC" -std=c11 -O2 -Wall -Wextra -Werror -DSILO_UNIT_WITH_FFMPEG \
      -I"$dev/include" -I"${overlay}/src/libavfilter" \
      "${overlay}/src/libavfilter/silo_color.c" \
      "${overlay}/tests/test_silo_unit.c" \
      $(PKG_CONFIG_PATH="$dev/lib/pkgconfig:$PKG_CONFIG_PATH" pkg-config --libs libavutil) \
      -Wl,-rpath,"$lib/lib" -lm \
      -o "$TMPDIR/test_silo_unit"
    "$TMPDIR/test_silo_unit"

    # Exercise CPU tone-mapping, fused downscaling, and option validation.
    $bin/bin/ffmpeg -v error -f lavfi -i testsrc2=s=320x180:d=0.1 \
      -vf "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc,silo_tonemap=tonemap=bt2390" \
      -f null -
    $bin/bin/ffmpeg -v error -f lavfi -i testsrc2=s=321x181:d=0.1 \
      -vf "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc,silo_tonemap=tonemap=bt2390:w=160:h=-2" \
      -f null -
    if $bin/bin/ffmpeg -v error -f lavfi -i testsrc2=s=320x180:d=0.1 \
      -vf "format=yuv420p10le,silo_tonemap=w=-2:h=0" -f null - 2>/dev/null; then
      echo "expected invalid silo_tonemap=w=-2:h=0 to fail" >&2
      exit 1
    fi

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
