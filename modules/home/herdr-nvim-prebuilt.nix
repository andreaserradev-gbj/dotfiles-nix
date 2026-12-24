{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  zlib,
}:
# herdr-nvim: persistent per-tab Neovim sidebar, file tree and review comments
# for herdr-app (pinned in tool-pins.json, bumped by nfb). Upstream ELFs link
# against glibc, libgcc_s and libz, so autoPatchelfHook patches both binaries
# while keeping the bundle layout intact under $out.
let
  pins = (builtins.fromJSON (builtins.readFile ./tool-pins.json))."herdr-nvim";
  version = pins.version;
  src = {
    url = pins.url;
    hash = pins."x86_64-linux";
  };
in
stdenv.mkDerivation {
  pname = "herdr-nvim";
  inherit version;

  src = fetchurl {
    inherit (src) url;
    inherit (src) hash;
  };

  sourceRoot = "herdr-nvim-app-x86_64-unknown-linux-gnu";

  nativeBuildInputs = [ autoPatchelfHook ];

  buildInputs = [
    zlib
    stdenv.cc.cc.lib
  ];

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"
    cp -r bin herdr-app lua plugin "$out/"
    chmod 755 "$out/bin/herdr-nvim" "$out/bin/herdr-nvim-launch"

    cat > "$out/bin/herdr-nvim-setup" <<EOF
    #!/bin/sh
    set -eu
    home="\''${HERDR_APP_HOME:-\$HOME/.config/herdr-app}"
    keys="\$home/keys.json"
    keys_link=""
    if [ -L "\$keys" ]; then
      keys_link="\$(readlink "\$keys")"
    fi

    # Copy to a writable scratch dir so fs::copy preserves u+w permissions
    # when staging mods and runtimes (otherwise a later upgrade fails to
    # overwrite 0444 files copied straight from /nix/store).
    tmp="\$(mktemp -d)"
    trap 'rm -rf "\$tmp"' EXIT
    cp -r "$out/bin" "$out/herdr-app" "$out/lua" "$out/plugin" "\$tmp/"
    chmod -R u+w "\$tmp"

    rc=0
    "\$tmp/bin/herdr-nvim" app-install "\$@" || rc=\$?

    # Restore Home Manager's keys.json symlink if app-install replaced it
    # (Nix owns keys.json with alt-* bindings to avoid niri's Super/cmd keys),
    # then restart herdr-app so it reloads the symlinked file (Nix store files
    # share epoch mtime, which can hide symlink swaps from live watchers).
    if [ -n "\$keys_link" ] && [ ! -L "\$keys" ]; then
      ln -sfn "\$keys_link" "\$keys"
      if [ "\$rc" -eq 0 ] && command -v herdr-app >/dev/null 2>&1; then
        herdr-app do app.restart >/dev/null 2>&1 || \
          echo "herdr-nvim-setup: run 'herdr-app do app.restart' to reload keys.json" >&2
      fi
    fi
    exit "\$rc"
    EOF
    chmod 755 "$out/bin/herdr-nvim-setup"

    runHook postInstall
  '';

  meta = {
    description = "Persistent Neovim sidebar and agent bridge for herdr-app (upstream prebuilt bundle)";
    homepage = "https://github.com/ChmaraX/herdr-nvim";
    license = lib.licenses.mit;
    mainProgram = "herdr-nvim";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
