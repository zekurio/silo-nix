{
  lib,
  buildGoModule,
  fetchFromGitHub,
  fetchPnpmDeps,
  fetchurl,
  go_1_27,
  libwebp,
  makeBinaryWrapper,
  nodejs_24,
  pkg-config,
  pnpm_10,
  pnpmConfigHook,
  silo-ffmpeg,
  stdenvNoCC,
  vips,
}:

let
  # Upstream has no tags or releases; its images are built from main.
  # update.sh writes this pin.
  release = lib.importJSON ./release.json;
  inherit (release) version rev;

  src = fetchFromGitHub {
    owner = "Silo-Server";
    repo = "silo-server";
    inherit rev;
    inherit (release) hash;
  };

  # go.mod names the Go patch release upstream requires, and raises it as soon
  # as one with security fixes is out. nixpkgs can take days to follow, so
  # build that release here until it does.
  go =
    if lib.versionAtLeast go_1_27.version release.go.version then
      go_1_27
    else
      go_1_27.overrideAttrs {
        inherit (release.go) version;
        src = fetchurl {
          url = "https://go.dev/dl/go${release.go.version}.src.tar.gz";
          inherit (release.go) hash;
        };
      };

  # The web app, exactly the tree web/embed.go embeds.
  web = stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "silo-server-web";
    inherit version src;

    sourceRoot = "${src.name}/web";

    pnpmDeps = fetchPnpmDeps {
      inherit (finalAttrs)
        pname
        version
        src
        sourceRoot
        ;
      pnpm = pnpm_10;
      fetcherVersion = 5;
      hash = release.pnpmDepsHash;
    };

    nativeBuildInputs = [
      nodejs_24
      pnpm_10
      pnpmConfigHook
    ];

    # The bundle needs a little over 2 GB of JavaScript heap. Node sizes its
    # default limit from the machine's memory, and on a 16 GB CI runner that
    # default is 2 GB, where the build aborts.
    env.NODE_OPTIONS = "--max-old-space-size=4096";

    # `pnpm run build` type-checks first with tsrs, a prebuilt binary that
    # does not run in the sandbox. Upstream's CI does that check; the bundle
    # does not depend on it.
    buildPhase = ''
      runHook preBuild
      pnpm exec vite build
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      cp -r dist "$out"
      runHook postInstall
    '';

    meta = {
      description = "Web app embedded in the Silo server";
      license = lib.licenses.agpl3Plus;
      platforms = lib.platforms.linux;
    };
  });
in
(buildGoModule.override { inherit go; }) {
  pname = "silo-server";
  inherit version src;

  inherit (release) vendorHash;

  subPackages = [ "cmd/silo" ];

  nativeBuildInputs = [
    makeBinaryWrapper
    pkg-config
  ];

  # internal/imageutil links libvips and libwebp through cgo.
  buildInputs = [
    libwebp
    vips
  ];

  # web/embed.go embeds web/dist. This runs in preConfigure because
  # buildGoModule copies preBuild and postPatch into the vendoring derivation,
  # which would then wait on the web app for nothing.
  preConfigure = ''
    rm -rf web/dist
    cp -r --no-preserve=mode ${web} web/dist
    test -f web/dist/index.html
  '';

  ldflags = [
    "-s"
    "-w"
    "-X github.com/Silo-Server/silo-server/internal/buildinfo.revisionOverride=${rev}"
    "-X github.com/Silo-Server/silo-server/internal/buildinfo.dirtyOverride=false"
  ]
  ++ lib.optional (
    release ? commitDate
  ) "-X github.com/Silo-Server/silo-server/internal/buildinfo.builtAtOverride=${release.commitDate}";

  # The tests start PostgreSQL and Redis in containers.
  doCheck = false;

  # Silo looks ffmpeg and ffprobe up on PATH. A suffix lets a service put its
  # own FFmpeg first.
  postInstall = ''
    wrapProgram "$out/bin/silo" \
      --suffix PATH : ${lib.makeBinPath [ silo-ffmpeg ]}
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    "$out/bin/silo" node-key generate --id 1 | grep -Eq '^snk1_1_'
    runHook postInstallCheck
  '';

  passthru = {
    inherit go web;
    ffmpeg = silo-ffmpeg;
  };

  meta = {
    description = "Self-hosted media server with Jellyfin and Audiobookshelf compatible APIs";
    homepage = "https://siloserver.org";
    downloadPage = "https://github.com/Silo-Server/silo-server";
    license = lib.licenses.agpl3Plus;
    mainProgram = "silo";
    platforms = lib.platforms.linux;
  };
}
