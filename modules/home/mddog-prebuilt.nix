{
  lib,
  stdenvNoCC,
  fetchurl,
}:
# mddog (`mdd`): the terminal Markdown viewer drawn with the kitty graphics
# protocol, which herdr-app's terminals implement. Prebuilt because upstream is
# not in nixpkgs and its own flake would build from source and lock a second
# nixpkgs (a darwin-only input of its own).
#
# LOAD-BEARING: the release asset is static-PIE — no interpreter and no NEEDED
# entries, nothing to patch — so dontStrip/dontPatchELF keep it byte-identical
# to the release tarball. It reads the system fontconfig at runtime
# (/etc/fonts/fonts.conf, or FONTCONFIG_FILE), which NixOS already provides.
let
  pins = (builtins.fromJSON (builtins.readFile ./tool-pins.json)).mddog;
  version = pins.version;
  src = {
    url = pins.url;
    hash = pins."x86_64-linux";
  };
in
stdenvNoCC.mkDerivation {
  pname = "mddog";
  inherit version;

  src = fetchurl {
    inherit (src) url;
    inherit (src) hash;
  };

  # Flat tarball: the binary sits at its root.
  sourceRoot = ".";

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 mdd "$out/bin/mdd"
    runHook postInstall
  '';

  meta = {
    description = "Terminal Markdown viewer with GitHub/Obsidian rendering (upstream prebuilt binary)";
    homepage = "https://mddog.dev";
    license = lib.licenses.mit;
    mainProgram = "mdd";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
