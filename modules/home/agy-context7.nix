# The context7 MCP server as agy sees it.
#
# A wrapper, because agy does NOT expand `${VAR}` in
# ~/.gemini/config/mcp_config.json (measured; doc/agy.md), so the bearer token
# cannot be templated there — and the repo rule is that a secret is read at its
# point of use, never written into a file it would land in (modules/home/shell.nix,
# "DO NOT COPY THE SECRET-EXPORT PATTERN").
#
# A plain file returning a derivation, not a Home Manager module: agy.nix needs
# this package TWICE — in `home.packages` (so the handshake is testable without
# agy) and as the `command` in the generated mcp_config.json — and two modules
# cannot share a `let` binding without one of them reaching for the other's
# option. Same shape as herdr-prebuilt.nix: called by agy.nix, installed only
# there.
#
# NOT the shell export shape: this process reads the file itself at start, so
# the token is in THIS process's environ and its children's — not in every
# shell on the box.
{ pkgs }:
pkgs.writeShellApplication {
  name = "context7-mcp-wrapped";
  runtimeInputs = [ pkgs.context7-mcp ];
  # The guard mirrors modules/home/shell.nix: an absent secret leaves the
  # variable empty, which context7 treats as anonymous mode — a quiet failure,
  # not a crash. writeShellApplication adds `set -euo pipefail`, so the `-r`
  # test is what keeps a missing file from aborting.
  text = ''
    if [ -z "''${CONTEXT7_API_KEY:-}" ] && [ -r /run/secrets/CONTEXT7_API_KEY ]; then
      CONTEXT7_API_KEY="$(cat /run/secrets/CONTEXT7_API_KEY)"
      export CONTEXT7_API_KEY
    fi
    exec context7-mcp "$@"
  '';
}
