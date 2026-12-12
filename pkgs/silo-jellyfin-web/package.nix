{
  lib,
  buildNpmPackage,
  fetchFromGitHub,
  go,
  nodejs_24,
  pango,
  pkg-config,
  runCommand,
  silo-server,
}:

let
  release = (lib.importJSON ../silo-server/release.json).jellyfinWeb;
  inherit (release) version rev;
  # Silo's installer normally clones a tag and runs npm at service runtime.
  # Reuse its exact source patch, checksumming and provenance code offline.
  component = runCommand "silo-web-component" { nativeBuildInputs = [ go ]; } ''
    sourceFile=${silo-server.src}/internal/jellycompat/web_component.go
    grep -Fx 'const DefaultJellyfinWebVersion = "${version}"' ${silo-server.src}/internal/config/config.go
    grep -F '"${version}":' "$sourceFile" | grep -F '"${rev}"'
    cp ${./component.go} main.go
    chmod +w main.go
    sed -n '
      /^[[:space:]]*DefaultWebSourceURL = /,/^[[:space:]]*webHTMLVideoPlayerSource /s/^[[:space:]]\+/const /p
      /^type WebComponentMetadata struct {/,/^}/p
      /^func \(patchManagedWebSources\|directoryChecksum\|writeWebMetadata\|writeWebSourceFile\)(/,/^}/p
    ' "$sourceFile" >> main.go
    GOCACHE="$TMPDIR/cache" go build -trimpath -o "$out" main.go
  '';
in
buildNpmPackage {
  pname = "silo-jellyfin-web";
  inherit version;
  src = fetchFromGitHub {
    owner = "jellyfin";
    repo = "jellyfin-web";
    inherit rev;
    inherit (release) hash;
  };

  inherit (release) npmDepsHash;
  nodejs = nodejs_24;
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ pango ];

  preBuild = ''
    # As in nixpkgs' jellyfin-web, use JS Sass instead of the bundled Dart VM.
    rm -r node_modules/sass-embedded*
    substituteInPlace webpack.common.js \
      --replace-fail "git describe --always --dirty" "echo ${rev}"
    ${component} patch
    # Limit webpack's worker pool even when the builder exposes many CPUs.
    echo 'const os = require("node:os"); os.availableParallelism = () => 3;' > "$TMPDIR/limit.cjs"
    export NODE_OPTIONS="--max-old-space-size=4096 --require=$TMPDIR/limit.cjs"
  '';
  npmBuildScript = "build:production";

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -r dist "$out/current"
    cp LICENSE "$out/current/"
    test -s "$out/current/index.html"
    grep -rl --include='*.js' SiloSeekReanchor "$out/current" > /dev/null
    ${component} "$out/current" ${version} ${rev} ${release.commitDate}
    runHook postInstall
  '';

  meta = {
    description = "Jellyfin Web with Silo's playback patch and component metadata";
    homepage = "https://github.com/jellyfin/jellyfin-web";
    license = lib.licenses.gpl2Plus;
    platforms = lib.platforms.linux;
  };
}
