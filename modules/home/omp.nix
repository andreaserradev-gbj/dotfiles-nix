{
  config,
  lib,
  osConfig,
  pkgs,
  omp,
  ...
}:
let
  # Prebuilt by default — modules/home/omp-prebuilt.nix says why. Swapping this
  # for the from-source package (the flake input's
  # `packages.${pkgs.stdenv.hostPlatform.system}.default`) changes nothing about
  # the settings below. The version of record is the tag in
  # modules/home/tool-pins.json, which `nfb` bumps together with this. The
  # prebuilt binary needs nix-ld (dev-gated, features/dev/nixos.nix).
  ompPkg = pkgs.callPackage ./omp-prebuilt.nix {
    system = pkgs.stdenv.hostPlatform.system;
  };

  # One list, two layers (the PI_CONFIG_FILES overlay below): they cannot drift.
  #
  # `antigravity-cli` is the ONLY provider that spends the flat Google AI Pro
  # plan — it spawns `agy acp` and drives it with the Google sign-in. omp must
  # never reach it: that plan is sold for Antigravity's own surfaces, and
  # Google's terms forbid reusing its entitlements outside the official runtime.
  #
  # `google` (GEMINI_API_KEY, AI Studio) and `google-vertex` (GCP) are different
  # products with their own billing and are deliberately NOT listed. Nor are the
  # two legacy subscription ids (`google-gemini-cli`, `google-antigravity`):
  # they are retired in this omp build, so listing them would buy nothing.
  deniedProviders = [ "antigravity-cli" ];

  # The overlay path, named once: the file below and both environment layers
  # must agree, or omp reads a different config depending on how it started.
  overlayPath = "${config.home.homeDirectory}/.omp/agent/no-subscription.yml";
in
# omp (oh-my-pi) — the coding agent, adopted per doc/adopting-tools.md and
# documented in doc/omp.md. Same gate as the other dev-only HM module
# (herdr.nix): hplaptop evaluates this to the empty config and never sees the
# package, the settings or the assets below.
#
# FILE SHAPE: `imports` must stay UNCONDITIONAL — putting the import inside the
# gate would define home-manager.users.<user>.imports, which is not an option.
# The gate inside `config` is safe: programs.omp.enable only takes effect there.
# The package is overridden to the prebuilt derivation above; the flake input's
# from-source package remains the fallback.
{
  imports = [ omp.homeManagerModules.default ];

  config = lib.mkIf osConfig.local.dev.enable {
    programs.omp = {
      enable = true;
      package = ompPkg;

      # omp rewrites its own ~/.omp/agent/config.yml at runtime (/settings,
      # /model role persistence — flock + atomic rewrite), so the upstream module
      # does not make it a store symlink: it copies a writable regular file and
      # RE-IMPOSES these declared settings on every home-manager switch. Runtime
      # edits survive until the next switch, so anything not declared here is
      # silently lost at the next rebuild.
      settings = {
        # Default model — Ollama Cloud's DeepSeek V4.1 Flash, the `1017` build.
        # `1017` is part of the MODEL ID (its own roster row: 1M ctx, 384K out,
        # images), not a thinking level: `omp models` lists
        # `deepseek-v4.1-flash` and `deepseek-v4.1-flash:1017` separately, and a
        # thinking level would append one more suffix (`…:1017:high`).
        #
        # Declared WITHOUT a thinking level on purpose. The previous default
        # (`zai/glm-5.3-flash:high`) pinned one, and the live config carried
        # `…:1017:high`; dropping it here is a choice, not an oversight — this
        # model is fast enough at its default, and pinning a level on a
        # provider's 1M-context build buys little. A runtime pick is wiped by
        # the next switch, so change it HERE if it is wrong.
        modelRoles.default = "ollama-cloud/deepseek-v4.1-flash:1017";

        # The subscription door, layer one of two. `antigravity-cli` spawns
        # `agy acp` on the Google sign-in — the flat AI Pro plan — and omp must
        # never reach it (the list's comment in the `let` block says why).
        # Measured: an explicit `--model antigravity-cli/…` then fails closed
        # with `Provider "antigravity-cli" is disabled`, and disabled providers
        # are excluded from getAvailable(), so they cannot be picked as a role
        # default, a retry fallback or the cheapest-vision fallback.
        #
        # `enabledModels` is NOT a gate — measured: a [zai/*, ollama/*] list
        # still offered all 55 Google models and still made a live Google call.
        disabledProviders = deniedProviders;

        # Web search walks modelRoles.web, not a model provider: without this it
        # falls through to keyless scrapes and browser-backed engines that need a
        # Chromium daemon. The ollama.com API key itself is NOT declarable — it
        # lives in omp's auth store (~/.omp/agent/agent.db, entered once per dev
        # host via /login ollama-cloud), the same manual per-host state as the
        # daemon's own `ollama signin` (doc/secrets.md).
        modelRoles.web = "web/ollama";

        # Onboarding suppression, two keys with distinct jobs. setupVersion
        # marks onboarding complete (omp's CURRENT_SETUP_VERSION) and is needed
        # because the activation wipes the runtime completion state the previous
        # config.yml carried. `startup.setupWizard = false` blanks all onboarding
        # scenes even if a future release bumps that constant (selectSetupScenes
        # returns [] when it is false).
        #
        # 3, not 2: omp itself wrote 3 into the live config.yml, so declaring 2
        # re-imposed a stale value on every switch. 2 was this repo's guess at
        # the constant, not a measurement of it.
        setupVersion = 3;
        "startup.setupWizard" = false;

        # The version check, off — matching herdr's update.version_check = false.
        # It GETs the GitHub releases API on
        # every launch to announce a version we could not install anyway: `omp
        # update` refuses on a /nix/store binary ("managed by Nix"), so the flake
        # pin is the only version story here.
        "startup.checkUpdate" = false;

        # User-picked UI preferences, observed being lost on a rebuild (2026-09-21)
        # because of that re-imposition. The catalog name is dark-catppuccin, not
        # catppuccin-mocha. Extend this block rather than re-picking at runtime.
        "theme.dark" = "dark-catppuccin";
        hideThinkingBlock = true;
      };
    };

    # MCP servers in omp's native Claude-style shape.
    #
    # home.file, NOT xdg.configFile: omp's base directory is ~/.omp/agent/, so an
    # xdg path would be silently ignored. Store symlink: a hand-edit fails loudly.
    # context7 auth is expanded from $CONTEXT7_API_KEY at discovery time (the
    # guarded export in shell.nix); an empty var yields anonymous mode rather than
    # a broken server.
    home.file.".omp/agent/mcp.json".text = builtins.toJSON {
      "$schema" = "https://json-schema.org/draft/2020-12/schema";
      mcpServers.nixos.command = "${pkgs.mcp-nixos}/bin/mcp-nixos";
      mcpServers.context7 = {
        type = "http";
        url = "https://mcp.context7.com/mcp";
        headers.Authorization = "Bearer \${CONTEXT7_API_KEY}";
      };
    };

    # The subscription door, layer two. `disabledProviders` is an ARRAY, so it
    # REPLACES per layer rather than merging: measured, a project `.omp/config.yml`
    # declaring its own list wiped the global entries and let an explicit
    # `--model antigravity-cli/…` through. A PI_CONFIG_FILES overlay loads AFTER
    # the project layer and re-asserts, and measured it held against such a
    # project config.
    #
    # JSON is valid YAML, so both layers come from the one `deniedProviders`
    # value and cannot drift.
    #
    # Caveats, deliberately not glossed: `omp --config x.yml` still beats the
    # overlay; unsetting PI_CONFIG_FILES or deleting this file re-opens the door
    # (a missing file is a hard error for every omp launch, so that fails loudly).
    # The durable guarantee is that omp never HOLDS an Antigravity credential —
    # no `agy` login, no token for that provider in agent.db. This is the second
    # line of defence, not the first.
    home.file.".omp/agent/no-subscription.yml".text = builtins.toJSON {
      disabledProviders = deniedProviders;
    };

    # BOTH layers of the environment, because they reach different processes and
    # NEITHER covers the other (measured 2026-12-07):
    #
    #   systemd.user.sessionVariables -> ~/.config/environment.d/ -> the user
    #     MANAGER. That is what herdr's unit and its panes inherit. It never
    #     reaches an interactive shell, so `omp` run from a terminal got no
    #     overlay — measured: the manager had PI_CONFIG_FILES while both
    #     `bash -lc` and `zsh -ic` showed it unset.
    #   home.sessionVariables -> hm-session-vars.sh -> login and interactive
    #     shells (.zshenv sources it), but NOT a service the manager starts.
    #
    # The overlay is only worth anything if it is present wherever omp runs, so
    # both are declared from one path and cannot disagree.
    systemd.user.sessionVariables.PI_CONFIG_FILES = overlayPath;
    home.sessionVariables.PI_CONFIG_FILES = overlayPath;

    # Provider credentials, override-only: the built-in `zai` provider keeps its
    # catalog endpoint (the global coding-plan URL) and models; only the key is
    # pinned, using omp's `!` syntax (run command, take trimmed stdout) so the
    # value never lands in a repo file. A models.yml apiKey deliberately beats
    # the stored login key, so no per-host `omp logout` is needed. Store symlink
    # like mcp.json above: a hand-edit fails loudly instead of drifting. Ollama
    # gets no entry — discovery comes from the daemon (/api/show).
    home.file.".omp/agent/models.yml".text = ''
      providers:
        zai:
          apiKey: "!cat /run/secrets/ZAI_API_KEY"
    '';

    # Global agent rules, user scope (config/agents/AGENTS.md). Discovery keeps
    # only ONE user-scope context file and foreign roots (`~/.agents/AGENTS.md`)
    # are opt-in through `enabledProviders`, so the native path is what loads
    # deterministically. Deliberately not RULES.md: the sticky variant is re-sent
    # on every request, and these belong in the once-per-session opening context.
    home.file.".omp/agent/AGENTS.md".source = ../../config/agents/AGENTS.md;

    # Shell completions, generated from live command metadata and cached in
    # ~/.cache: the generator boots the full agent core, so regenerating on every
    # zsh start would be a measurable tax. The cache is refreshed once the binary
    # is newer than it — i.e. after a tag bump. initContent, not the deprecated
    # initExtra.
    programs.zsh.initContent = ''
      # cached; refreshed when the omp binary is newer (modules/home/omp.nix)
      if command -v omp >/dev/null 2>&1; then
        _omp_comp_cache="''${XDG_CACHE_HOME:-$HOME/.cache}/omp/zsh-completions.zsh"
        _omp_bin="$(command -v omp)"
        if [[ ! -s "$_omp_comp_cache" || "$_omp_bin" -nt "$_omp_comp_cache" ]]; then
          mkdir -p "''${_omp_comp_cache:h}"
          omp completions zsh > "$_omp_comp_cache" 2>/dev/null
        fi
        [[ -s "$_omp_comp_cache" ]] && source "$_omp_comp_cache"
        unset _omp_comp_cache _omp_bin
      fi
    '';
  };
}
