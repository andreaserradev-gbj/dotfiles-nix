{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
  libxcb,
  libxkbcommon,
  system,
  wayland,
  vulkan-loader,
  libglvnd,
}:
# herdr-app (the desktop client) from upstream's prebuilt release tarball. There
# is no nixpkgs package and the app repo has no flake; the vendor installer
# writes outside the store, so the pin in tool-pins.json is the version of
# record and `nfb` bumps it. The TUI in herdr.nix is a *different* program
# (herdr on herdr-core's server); both coexist.
#
# LOAD-BEARING: never install herdr-app.svg beside the binary. `update::find_root`
# (src/update.rs) recognises an install dir by that file, so the self-updater is
# inert precisely because the icon lives only under share/icons and the ELF
# under libexec. The core needs no such trick: its path is a store path.
#
# The binary has NEEDED libxcb/libxkbcommon (autoPatchelfHook fixes those), but
# Wayland, EGL and Vulkan are dlopen'd and therefore invisible to it — without
# the wrapper's LD_LIBRARY_PATH the app panics at startup with "failed to
# connect to Wayland compositor: The wayland library could not be loaded".
let
  pins = (builtins.fromJSON (builtins.readFile ./tool-pins.json))."herdr-app";
  version = pins.version;
  srcs = {
    x86_64-linux = {
      url = "https://releases.herdr.dev/app/${version}/herdr-app-linux-x86_64.tar.gz";
      hash = pins."x86_64-linux";
    };
    aarch64-linux = {
      url = "https://releases.herdr.dev/app/${version}/herdr-app-linux-aarch64.tar.gz";
      hash = pins."aarch64-linux";
    };
  };
  src = srcs.${system} or (throw "herdr-app-prebuilt: unsupported system ${system}");
in
stdenv.mkDerivation {
  pname = "herdr-app";
  inherit version;

  src = fetchurl {
    inherit (src) url;
    inherit (src) hash;
  };

  # The tarball's single top-level directory holds the binary and its icon.
  sourceRoot = "herdr-app";

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
  ];

  buildInputs = [
    libxcb
    libxkbcommon
    stdenv.cc.cc.lib
  ];

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    install -Dm755 herdr-app "$out/libexec/herdr-app"
    install -Dm644 herdr-app.svg "$out/share/icons/hicolor/scalable/apps/herdr-app.svg"
    install -Dm644 LICENSE "$out/share/licenses/herdr-app/LICENSE"
    install -Dm644 THIRD-PARTY-NOTICES "$out/share/licenses/herdr-app/THIRD-PARTY-NOTICES"

    makeWrapper "$out/libexec/herdr-app" "$out/bin/herdr-app" \
      --prefix LD_LIBRARY_PATH : ${
        lib.makeLibraryPath [
          wayland
          vulkan-loader
          libglvnd
        ]
      }

    runHook postInstall
  '';

  meta = {
    description = "Herdr desktop app for herdr-core (upstream prebuilt binary)";
    homepage = "https://herdr.dev";
    license = lib.licenses.asl20;
    mainProgram = "herdr-app";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
