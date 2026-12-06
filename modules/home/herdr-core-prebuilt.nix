{
  lib,
  stdenvNoCC,
  fetchurl,
  system,
}:
# herdr-core (`hc`): the server that keeps terminals and agents alive when the
# app window closes. herdr-app finds it on PATH and accepts it only when
# `--version` starts with "hc " (core_bin.rs), so both names must be installed —
# mods and humans call `hc`, the app's own discovery probes both.
#
# The binary is static-PIE: no interpreter and no NEEDED entries, nothing to
# patch — same policy as herdr-prebuilt.nix, and dontStrip/dontPatchELF keep the
# bytes identical to the release asset.
let
  pins = (builtins.fromJSON (builtins.readFile ./tool-pins.json))."herdr-core";
  version = pins.version;
  srcs = {
    x86_64-linux = {
      url = "https://releases.herdr.dev/core/${version}/herdr-core-linux-x86_64.tar.gz";
      hash = pins."x86_64-linux";
    };
    aarch64-linux = {
      url = "https://releases.herdr.dev/core/${version}/herdr-core-linux-aarch64.tar.gz";
      hash = pins."aarch64-linux";
    };
  };
  src = srcs.${system} or (throw "herdr-core-prebuilt: unsupported system ${system}");
in
stdenvNoCC.mkDerivation {
  pname = "herdr-core";
  inherit version;

  src = fetchurl {
    inherit (src) url;
    inherit (src) hash;
  };

  # Flat tarball: the binary sits at its root beside LICENSE.
  sourceRoot = ".";

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall

    install -Dm755 herdr-core "$out/bin/herdr-core"
    ln -s herdr-core "$out/bin/hc"
    install -Dm644 LICENSE "$out/share/licenses/herdr-core/LICENSE"
    install -Dm644 THIRD-PARTY-NOTICES "$out/share/licenses/herdr-core/THIRD-PARTY-NOTICES"

    runHook postInstall
  '';

  meta = {
    description = "herdr-core server (upstream prebuilt binary)";
    homepage = "https://herdr.dev";
    license = lib.licenses.asl20;
    mainProgram = "herdr-core";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
