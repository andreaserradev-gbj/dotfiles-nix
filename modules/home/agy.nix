{
  lib,
  osConfig,
  pkgs,
  ...
}:
# agy — Google Antigravity (CLI + App + IDE), adopted per doc/adopting-tools.md.
#
# Gate is dev AND desktop, the same pair herdr-app.nix uses: geekom is the only
# host with both (hplaptop has desktop but no dev tooling). The CLI rides the
# same gate as the IDE on purpose — one host, one sign-in, and hplaptop never
# gets a subscription-bound binary it has no use for.
#
# All three packages are unfree, reuse the stable nixpkgs derivations with
# upstream release pins from tool-pins.json (`nfb`), and are installed
# UNMODIFIED: Google's terms permit the harness through its supported
# interfaces and prohibit modifying or bypassing it (doc/agy.md, "Policy").
# Never patch, wrap or script agy.
let
  # Local allowUnfreePredicate on pkgs.path keeps these unfree entries out of
  # modules/nixos/common.nix so hplaptop's closure stays untouched.
  #
  # `localSystem`, not `system`: same drvPath, no deprecated argument form.
  allowed = [
    "antigravity-cli"
    "antigravity-hub"
    "antigravity-ide"
  ];
  agyPkgs = import pkgs.path {
    localSystem = {
      system = pkgs.stdenv.hostPlatform.system;
    };
    config.allowUnfreePredicate = p: builtins.elem (lib.getName p) allowed;
  };

  pins = builtins.fromJSON (builtins.readFile ./tool-pins.json);
  pinPkg =
    base: pin:
    base.overrideAttrs (old: {
      inherit (pin) version;
      src = pkgs.fetchurl {
        inherit (pin) url;
        hash = pin."x86_64-linux";
      };
      passthru =
        (old.passthru or { }) // lib.optionalAttrs (pin ? vscodeVersion) { inherit (pin) vscodeVersion; };
    });

  antigravity-cli = pinPkg agyPkgs.antigravity-cli pins.antigravity-cli;
  # Upstream renamed the hub executable from `antigravity` to `antigravity-app`
  # inside the tarball; wrap whichever exists so both old and new tarballs build.
  antigravity-hub = (pinPkg agyPkgs.antigravity-hub pins.antigravity-hub).overrideAttrs {
    postFixup = ''
      hub_bin="$out/share/antigravity/antigravity-app"
      [ -x "$hub_bin" ] || hub_bin="$out/share/antigravity/antigravity"
      makeShellWrapper "$hub_bin" $out/bin/antigravity \
        "''${gappsWrapperArgs[@]}" \
        --add-flags "\''${NIXOS_OZONE_WL:+\''${WAYLAND_DISPLAY:+--ozone-platform-hint=auto --enable-features=WaylandWindowDecorations}}"
    '';
  };
  # buildVscode checks vscodeVersion at eval time for wrapper flags; if upstream
  # jumps past what stable's buildVscode supports, override or bump nixpkgs.
  antigravity-ide = pinPkg agyPkgs.antigravity-ide pins.antigravity-ide;

  context7Wrapper = pkgs.callPackage ./agy-context7.nix { };
  computerUseLinux = pkgs.callPackage ./computer-use-linux-prebuilt.nix { };

  # Packaged from the verbatim script under config/agy/ with build-time syntax
  # checking, the full behavioural suite, and a direct python3 shebang (no shell
  # wrapper on each refresh).
  #
  # The tests run HERE, inside the derivation that ships the script, so a
  # behaviour change cannot reach a host without its suite passing — the same
  # "the check IS the artifact" shape as features/niri/home.nix. Nothing in this
  # build executes `agy`: the suite only reads JSON fixtures (doc/agy.md).
  # PYTHONDONTWRITEBYTECODE + PYTHONPYCACHEPREFIX keep __pycache__ out of both the
  # repo and the store output.
  statusline =
    pkgs.runCommand "agy-statusline"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        export PYTHONPYCACHEPREFIX="$TMPDIR"
        export PYTHONDONTWRITEBYTECODE=1
        mkdir -p src
        cp ${../../config/agy/statusline.py} src/statusline.py
        cp ${../../config/agy/test_statusline.py} src/test_statusline.py
        python3 -m py_compile src/statusline.py src/test_statusline.py
        python3 -B -m unittest discover -s src -p 'test_*.py' -v
        install -Dm755 ${../../config/agy/statusline.py} "$out/bin/agy-statusline"
        substituteInPlace "$out/bin/agy-statusline" \
          --replace-fail '#!/usr/bin/env python3' '#!${pkgs.python3}/bin/python3'
      '';

  # GENERATED, not a repo asset, and that is the one exception to the
  # verbatim-asset rule: both entries are store paths the module computes, so a
  # checked-in copy would be a second thing to keep in sync (and would drift on
  # any nixpkgs bump). The values are still static text — no secret is templated
  # here; context7's token comes from the wrapper at process start.
  #
  # Schema: one transport per server. `command` (+ optional args/env/cwd) for
  # stdio. Deliberately NOT set: enabledTools/disabledTools (the agent should
  # see everything both servers offer) and tools.*.eager (eager schemas cost
  # tokens every turn; lazy is the default and correct here).
  mcpConfig = pkgs.writeText "agy-mcp_config.json" (
    builtins.toJSON {
      mcpServers = {
        # nixpkgs and NixOS option docs, the same server omp uses
        # (modules/home/omp.nix). stdio, no credentials.
        nixos.command = "${pkgs.mcp-nixos}/bin/mcp-nixos";
        # context7: the wrapper reads /run/secrets/CONTEXT7_API_KEY itself,
        # because agy does not expand ${VAR} in this file.
        context7 = {
          command = "${context7Wrapper}/bin/context7-mcp-wrapped";
          # Well under agy's 300 s connect default: a docs lookup that has not
          # answered in a minute is not going to.
          timeoutSeconds = 60;
        };
        computer-use-linux = {
          command = "${computerUseLinux}/bin/computer-use-linux";
          args = [ "mcp" ];
        };
      };
    }
  );
in
lib.mkIf (osConfig.local.dev.enable && osConfig.local.desktop.enable) {
  home.packages = [
    antigravity-cli
    antigravity-hub
    antigravity-ide
    # The context7 MCP server as agy reaches it. Installed here (not in its own
    # module) so the handshake is testable without agy: the wrapper reads the
    # key at process start, agy's mcp_config.json only names this binary.
    context7Wrapper
    computerUseLinux
    statusline
  ];

  # A read-only store symlink, so a hand-edit fails loudly instead of drifting.
  # agy only REWRITES this file when you mutate it through the CLI — `agy mcp
  # add` / `agy mcp disable` — which therefore replaces the link with a regular
  # file and is unsupported here: to add a server, edit this module and switch.
  # Recovery after an accidental CLI mutation: delete the plain file, run
  # home-manager switch (doc/agy.md, "Ownership").
  #
  # The path is ~/.gemini/config/, NOT ~/.config: agy keeps its global config
  # under $HOME/.gemini, which is why this is home.file and not xdg.configFile.
  home.file.".gemini/config/mcp_config.json".source = mcpConfig;
}
