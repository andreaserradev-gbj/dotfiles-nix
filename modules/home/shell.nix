{
  pkgs,
  config,
  lib,
  osConfig,
  user,
  ...
}:
let
  # The checkout directory, derived from the flake identity in user.nix so a
  # fork that edits only that file keeps working. `~` must stay literal: the
  # aliases expand it at runtime. NH_FLAKE needs the absolute form.
  repoName = builtins.baseNameOf user.repo;
  repo = "~/${repoName}";
  repoAbs = "${config.home.homeDirectory}/${repoName}";

  # Flags `nrs`/`nrt` carry on hosts with the loopback seam on (geekom): a
  # switch's phase 1 can restart the display stack and kill the session that
  # launched it, while an activation under sshd is outside that scope (the seam
  # is owned by features/loopback-rebuild/nixos.nix).
  #
  # --hostname is REQUIRED, not redundant: with --target-host set, nh otherwise
  # derives the flake attribute from the target ("localhost"), which is not a
  # nixosConfiguration here. nh reads the remote sudo password locally and pipes
  # it over stdin, so no TTY juggling.
  loop = lib.optionalString osConfig.local.loopbackRebuild.enable " --target-host ${user.username}@localhost --hostname ${osConfig.networking.hostName}";

  # config/zsh/_pnpm is pnpm's shipped completion with the ~50 global flags
  # filtered out — they buried the package.json script names — and it explains
  # itself; shipping our own copy also drops the pkgs.pnpm build dependency. It
  # still has to be installed into fpath here: a dev shell only puts pnpm on PATH
  # and never touches fpath, so the completion would never be reachable.
  pnpmZshCompletion = pkgs.runCommand "pnpm-zsh-completion" { } ''
    install -Dm444 ${../../config/zsh/_pnpm} "$out/share/zsh/site-functions/_pnpm"
  '';
in
lib.mkIf osConfig.local.dev.enable {
  programs.zsh = {
    enable = true;
    enableCompletion = true;
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;

    oh-my-zsh = {
      enable = true;
      plugins = [
        "git"
        "npm"
        "docker"
      ];
    };

    history = {
      size = 10000;
      save = 10000;
      ignoreDups = true;
      ignoreSpace = true;
      share = true;
    };

    shellAliases = {
      nv = "nvim";
      zj = "zellij";
      hd = "herdr";
      lz = "lazygit";
      cls = "clear && fastfetch";
      zshconfig = "nvim ${repo}/modules/home/shell.nix"; # the file this shell IS; `nixcfg` = the whole repo

      l = "eza --icons";
      lg = "eza --tree --level=1 --icons --git --git-ignore";
      lg2 = "eza --tree --level=2 --icons --git --git-ignore";
      lg3 = "eza --tree --level=3 --icons --git --git-ignore";
      ll = "eza -lg --icons";
      # oh-my-zsh's lib/directories.zsh aliases `la` to `ls -lAh` and our
      # aliases are emitted after it. Redefine it rather than leave `ls` in the
      # mix; `-A` (almost-all) is the hidden-file half, `-g` matches `ll`.
      la = "eza -lAg --icons";

      # `cdz` is zoxide (programs.zoxide below) under the name actually typed; an
      # alias nothing in the config reads is not dead code.
      cdz = "z";

      # --- NixOS / flake (repo = ~/dotfiles-nix; host = the local hostname) ---
      # Rebuilds and GC go through nh (programs.nh below); raw nixos-rebuild still works.
      nrb = "nh os boot";
      nrp = "nh os build";
      nrs = "nh os switch --ask${loop}";
      nrt = "nh os test${loop}";
      nfb = "${repo}/scripts/nfb.sh";
      # The repo's static gate. `nix flake check` cannot see nixosConfigurations
      # at all and the flake defines no `checks`, so it said almost nothing about
      # this repo; scripts/verify.sh runs the real gates (doc/workflow.md).
      nfc = "${repo}/scripts/verify.sh";
      nup = "${repo}/scripts/nup.sh";
      nfi = "nix flake init -t ${repo}#devshell";
      nfp = "nix flake init -t ${repo}#python-devshell";
      # Bulk GC (keep newest), then prune the boot menu. The pruning call comes
      # from the PROFILE path, never `/run/current-system`: after `nrb` stages a
      # generation the running system's binary rewrites the bootloader with ITSELF
      # as default — silently discarding the staged update, no error anywhere.
      # The same rule, with the hplaptop alias, is in modules/home/maintenance.nix.
      ngca = "nh clean all && sudo /nix/var/nix/profiles/system/bin/switch-to-configuration boot";
      # ngl (list), ngd (diff) and ngc (interactive GC) are functions in
      # initContent below, sharing the _gens formatter.
      nixcfg = "cd ${repo}";
      speedtest = "NIXPKGS_ALLOW_UNFREE=1 nix run --impure nixpkgs#ookla-speedtest -- --accept-license --accept-gdpr"; # unfree per-invocation, not a global predicate
    };

    sessionVariables = {
      EDITOR = "nvim";
      VISUAL = "nvim";
      DIRENV_LOG_FORMAT = "";
    };

    # NOTE — everything inside this `initContent` string is literal .zshrc text,
    # comments included: adding a line here CHANGES the derivation, it is not a
    # free annotation the way a Nix comment (like this one) is.
    #
    # DO NOT COPY THE SECRET-EXPORT PATTERN BELOW FOR A HIGHER-VALUE SECRET:
    # exporting one puts it in every child process's environ, readable via
    # /proc/<pid>/environ and leaked by anything that dumps the environment (a
    # crash reporter, `env` in a pasted bug report, a CI log). It is acceptable
    # for a low-value, rate-limit-scoped key; anything else — SSH keys, cloud
    # tokens, passwords — belongs in /run/secrets, read at the point of use.
    initContent = ''
      # CONTEXT7_API_KEY — runtime secret for the context7 MCP server
      # (expanded from the environment by ~/.omp/agent/mcp.json;
      # modules/home/omp.nix). Provisioned by sops-nix on dev-enabled hosts
      # only: the guard keeps shells quiet where the secret is not provisioned
      # yet, and an empty var leaves context7 in anonymous mode.
      export CONTEXT7_API_KEY="$(cat /run/secrets/CONTEXT7_API_KEY 2>/dev/null)"

      # TYPESAFE_API_KEY — runtime secret for ~/code/typesafe-lab's `real`
      # provider (src/typesafe/real.ts reads it from the env). Same provisioning
      # and same guard as CONTEXT7_API_KEY above; the consumer's loadEnvInto
      # (src/cli.ts) only fills vars NOT already in the environment, so this
      # export wins over the project's .env.
      export TYPESAFE_API_KEY="$(cat /run/secrets/TYPESAFE_API_KEY 2>/dev/null)"

      # fzf navigation helpers. An empty selection (Esc) must not cd to "" or
      # open nvim on nothing, which is what an unguarded `$(… | fzf)` does.
      fcd() {
        local dir
        dir="$(find . -type d -not -path '*/.*' | fzf)" || return
        [ -n "$dir" ] || return
        cd "$dir" && l
      }
      fv() {
        local file
        file="$(find . -type f -not -path '*/.*' | fzf)" || return
        [ -n "$file" ] || return
        nvim "$file"
      }

      # devdash — launch the dev-workflow plugin's dashboard TUI. The skill is
      # npx-installed (unversioned, unlike the macOS copy's Claude plugin
      # registry), so it is looked up in the two skill roots the installer
      # writes, at call time. Extra args pass through (`--scan <dir>`).
      devdash() {
        local dir
        for dir in "$HOME/.agents/skills/dev-dashboard-tui" "$HOME/.claude/skills/dev-dashboard-tui"; do
          if [ -f "$dir/scripts/launch.sh" ]; then
            bash "$dir/scripts/launch.sh" "$@"
            return
          fi
        done
        print -ru2 -- 'devdash: dev-dashboard-tui skill not installed (npx skills add andreaserradev-gbj/dev-workflow)'
        return 1
      }

      # vts — serve the current project's Vite dev server to the phone over the
      # tailnet. Three flags are load-bearing, not taste: `--host 127.0.0.1`
      # because Vite binds ::1 by default and `tailscale serve` proxies only to
      # http://127.0.0.1 (the v6 loopback answers 500, localhost 403, nothing
      # but this works); `--strictPort` because a drifted port leaves the serve
      # entry pointing at nothing; and the allowlist because serve forwards the
      # ORIGINAL Host header, so Vite's DNS-rebinding guard rejects the tailnet
      # name with 403 until it is named. The name is read from tailscaled at run
      # time rather than written here: this repo is public, and a node FQDN does
      # not need to be in it. `--no-install` keeps npx from fetching a vite the
      # project did not pin. Runbook: doc/dev-environments.md.
      vts() {
        local fqdn
        fqdn=$(tailscale status --json 2>/dev/null | jq -r '.Self.DNSName // empty' | sed 's/\.$//')
        [ -n "$fqdn" ] || { print -ru2 -- 'vts: tailscale is not running — `sudo tailscale up` first'; return 1; }
        __VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS="$fqdn" \
          npx --no-install vite --host 127.0.0.1 --port 5173 --strictPort "$@"
      }

      # _gens — aligned generation table (gen · date · kernel · "<- current"),
      # the single source of truth shared by ngl / ngd / ngc.
      _gens() {
        nixos-rebuild list-generations 2>/dev/null | awk '
          NR>1 { printf "%-5s %s %s   kernel %s%s\n", $1, $2, $3, $5, ($8=="True" ? "   <- current" : "") }'
      }
      ngl() { _gens; }

      # nfu — bump every input. The lock bump moves whatever hosts those inputs
      # reach, which is intended by construction, so `check-hosts.sh` reports the
      # movers against `verified` instead of needing a recorded baseline.
      nfu() {
        nix flake update --flake "${repoAbs}"
      }

      # nfud — the dry-run twin of nfu: resolve every input, write the would-be
      # flake.lock to a temp file, print what moved, discard it. `nix flake
      # update` accepts no --dry-run and no --no-write-lock-file;
      # --output-lock-file is the supported equivalent. The exit status IS the
      # answer: 0 = nothing would move, 1 = something would, 2 = the resolution
      # itself failed. The per-node summary leads because a raw lock diff shows
      # rev and narHash edits without naming the input they belong to.
      nfud() {
        local tmp rc
        tmp=$(mktemp -t nfud.XXXXXX) || return 2
        if ! nix flake update --flake "${repoAbs}" --output-lock-file "$tmp"; then
          rm -f "$tmp"
          print -ru2 -- 'nfud: input resolution failed'
          return 2
        fi
        jq -rn --slurpfile o "${repoAbs}/flake.lock" --slurpfile n "$tmp" '
          def short: if . == null then "-" else .[0:7] end;
          ($o[0].nodes) as $O | ($n[0].nodes) as $N
          | [($O | keys[]), ($N | keys[])] | unique[]
          | . as $k
          | select(($O[$k].locked.rev // "") != ($N[$k].locked.rev // ""))
          | "\($k): \($O[$k].locked.rev | short) -> \($N[$k].locked.rev | short)"
        '
        diff -u "${repoAbs}/flake.lock" "$tmp"
        rc=$?
        rm -f "$tmp"
        case $rc in
          0) print -r -- 'nfud: no input would move'; return 0 ;;
          1) return 1 ;;
          *) print -ru2 -- "nfud: diff failed (rc=$rc)"; return 2 ;;
        esac
      }

      # _pick_gens ROWS PROMPT HEADER — fzf-multi-pick from ROWS; prints the
      # chosen generation numbers (one per line, sorted). Shared by ngd and ngc.
      _pick_gens() {
        print -r -- "$1" | FZF_DEFAULT_OPTS='--height=60% --layout=reverse --border --info=inline' \
          fzf --multi --no-sort --prompt="$2" --header="$3" | awk '{print $1}' | sort -n
      }

      # ngd — nvd generation diff via fzf. Pick ONE generation (diff vs the
      # running system) or TAB two+ (diff oldest vs newest of the picks).
      ngd() {
        local sel gens
        sel=$(_pick_gens "$(_gens)" 'diff generation> ' 'TAB=mark more  .  1 pick = vs current  .  2+ = oldest vs newest')
        [ -n "$sel" ] || return
        gens=("''${(@f)sel}")
        if (( ''${#gens} == 1 )); then
          nvd diff /nix/var/nix/profiles/system-''${gens[1]}-link /run/current-system
        else
          nvd diff /nix/var/nix/profiles/system-''${gens[1]}-link /nix/var/nix/profiles/system-''${gens[-1]}-link
        fi
      }

      # ngc — interactive GC. fzf-pick which generations to DELETE (the running
      # gen is never offered), confirm, reclaim the store, prune the boot menu
      # from the profile path for the reason on the ngca alias above.
      ngc() {
        local rows sel gens
        rows=$(_gens | grep -vF -- '<- current')
        [ -n "$rows" ] || { echo "No deletable generations."; return; }
        sel=$(_pick_gens "$rows" 'delete generation> ' 'TAB=mark  .  ENTER=delete  .  ESC=cancel  .  current gen is protected')
        [ -n "$sel" ] || return
        gens=("''${(@f)sel}")
        print -r -- "Delete system generations: $gens"
        read -q "REPLY?Proceed? [y/N] " || { echo; return; }
        echo
        sudo nix-env -p /nix/var/nix/profiles/system --delete-generations $gens &&
        sudo nix-collect-garbage &&
        sudo /nix/var/nix/profiles/system/bin/switch-to-configuration boot
      }

      # Alt+Left/Right move by word. Ghostty 1.3.1 binds no Alt+arrow by
      # default, so a terminal sends the xterm sequence ESC [ 1 ; 3 D/C straight
      # through — nothing to remap on the terminal side. Inside herdr those
      # chords are consumed by pane focus, so ^[b/^[f remain the in-pane jump.
      bindkey '^[[1;3D' backward-word
      bindkey '^[[1;3C' forward-word

      # The result label counts matches; a per-entry `--header-label` would
      # need a `file --brief {}` bind that is wrong for the history and
      # directory pickers, where the entry is not a path.
      export FZF_DEFAULT_OPTS="
          --style full
          --border --padding 1,2
          --input-label ' Input '
          --bind 'result:transform-list-label:
              if [[ -z \$FZF_QUERY ]]; then
                echo \" \$FZF_MATCH_COUNT items \"
              else
                echo \" \$FZF_MATCH_COUNT matches for [\$FZF_QUERY] \"
              fi
              '
          --color 'border:#aaaaaa,label:#cccccc'
          --color 'list-border:#669966,list-label:#99cc99'
          --color 'input-border:#996666,input-label:#ffcccc'
          --color 'header-border:#6699cc,header-label:#99ccff'
      "
    '';
  };

  # nh — nicer nixos-rebuild/GC front-end, backing the nr*/ngca aliases above.
  # NH_FLAKE (set from `flake`) lets `nh os …` run with no path/host args.
  programs.nh = {
    enable = true;
    flake = repoAbs;
  };

  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
  };
  programs.zoxide = {
    enable = true;
    enableZshIntegration = true;
  };
  programs.direnv = {
    enable = true;
    enableZshIntegration = true;
    nix-direnv.enable = true;
  };
  home.packages = [
    pkgs.eza
    # GitHub CLI — PR-first workflow against this repo (branch → PR → CI → merge),
    # dev-gated with the rest of shell.nix so hplaptop needs neither PRs nor the
    # ~/.config/gh auth state it would drop there.
    pkgs.gh
    pkgs.file
    pkgs.nvd
    pnpmZshCompletion
  ];

  # compinit caches its fpath scan in ~/.zcompdump-* and decides freshness by
  # mtime, but Nix pins every store mtime to 1970, so a newly added completion
  # stays invisible and Tab silently does nothing (same failure mode as the nvim
  # luac cache). Wipe it on every activation; the next shell rebuilds it.
  home.activation.clearZshCompdump = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run rm -f "${config.home.homeDirectory}"/.zcompdump*
  '';

  home.sessionPath = [ "${config.home.homeDirectory}/.local/bin" ];
}
