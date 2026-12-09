# registry-check-test.nix — negative controls for features/registry-check-lib.nix.
#
# The check is only worth trusting if it FAILS on the inputs it exists to catch.
# Every case below drives the real library with an in-memory fixture and asserts
# the outcome, rather than reading a passing report and believing it.
#
# Run it as:
#
#   nix eval --json --impure --expr 'import ./features/registry-check-test.nix'
#
# On success: { ok = true; passed = <n>; }. On any failure it throws a message
# naming every failing assertion, so one run reports all of them.
#
# Fixtures are double-quoted strings, not indented ones: several cases are ABOUT
# indented-string lexing, and writing those inside an indented string would nest
# the very construct under test.
let
  lib = import ./registry-check-lib.nix;

  consumer = text: {
    label = "fixture.nix";
    inherit text;
  };

  # accepted { registry, files } -> true when the checker ACCEPTED the fixture.
  accepted =
    { registry, files }:
    (builtins.tryEval (
      builtins.deepSeq (lib.checkRegistry {
        inherit registry;
        inherit files;
      }) true
    )).success;

  # A registry with one path-valued entry per name given.
  registryWith = names: {
    nixos = builtins.listToAttrs (
      map (name: {
        inherit name;
        value = ../../features/dev/nixos.nix;
      }) names
    );
  };

  devRegistry = registryWith [ "dev" ];
  niriRegistry = registryWith [ "niri" ];

  # orphaned args — true when the checker REFUSED the fixture.
  orphaned = args: !(accepted args);

  cases = [
    {
      name = "orphan: no consumer at all";
      ok = orphaned {
        registry = devRegistry;
        files = [ ];
      };
    }
    {
      name = "orphan: reference only in a # comment";
      ok = orphaned {
        registry = devRegistry;
        files = [
          (consumer "let\n  # features.nixos.dev moved elsewhere\n  x = 1;\nin\nx\n")
        ];
      };
    }
    {
      name = "orphan: reference only in a /* */ block comment";
      ok = orphaned {
        registry = devRegistry;
        files = [
          (consumer "/* features.nixos.dev is registered here\n   but the block comment hides it */\n{ x = 1; }\n")
        ];
      };
    }
    {
      name = "orphan: reference only in a double-quoted string";
      ok = orphaned {
        registry = devRegistry;
        files = [ (consumer "{ message = \"the features.nixos.dev module is gone\"; }\n") ];
      };
    }
    {
      name = "orphan: reference only in an indented string";
      ok = orphaned {
        registry = devRegistry;
        files = [ (consumer "{ message = ''\n  the features.nixos.dev module is gone\n''; }\n") ];
      };
    }
    {
      name = "orphan: indented string with ''-escapes does not end early";
      ok = orphaned {
        registry = devRegistry;
        files = [
          (consumer "{ message = ''\n  features.nixos.dev ''\${x} and a '''q''' and ''\\t tab\n''; }\n")
        ];
      };
    }
    {
      name = "orphan: reference only inside an interpolation of a string";
      ok = orphaned {
        registry = devRegistry;
        # The reference sits in the string tail AFTER the interpolation closes,
        # so only the string rule can explain its absence from the code.
        files = [ (consumer "{ message = \"x \${builtins.toString 1} features.nixos.dev\"; }\n") ];
      };
    }
    {
      name = "orphan: features.nixos.dev-extra does not consume dev";
      ok = orphaned {
        registry = devRegistry;
        files = [ (consumer "{ x = features.nixos.dev-extra; }\n") ];
      };
    }
    {
      name = "orphan: features.nixos.dev' does not consume dev";
      ok = orphaned {
        registry = devRegistry;
        files = [ (consumer "{ x = features.nixos.dev'; }\n") ];
      };
    }
    {
      name = "accept: reference in ordinary code";
      ok = accepted {
        registry = devRegistry;
        files = [ (consumer "let m = import ./registry.nix; in m.nixos.dev\n") ];
      };
    }
    {
      name = "accept: inline-import spelling ).nixos.niri";
      ok = accepted {
        registry = niriRegistry;
        files = [
          (consumer "{ imports = [ (import ./features/registry.nix).nixos.niri ]; }\n")
        ];
      };
    }
    {
      name = "reject: module attrset entry (badShape)";
      ok = orphaned {
        registry.nixos.bad = {
          imports = [ ];
        };
        files = [ (consumer "{ x = features.nixos.bad; }\n") ];
      };
    }
    {
      name = "reject: lambda entry (badShape)";
      ok = orphaned {
        registry.nixos.bad = _: { };
        files = [ (consumer "{ x = features.nixos.bad; }\n") ];
      };
    }
    {
      name = "accept: path list entry";
      ok = accepted {
        registry.home.multi = [
          ../../features/dev/nixos.nix
          ../../features/niri/nixos.nix
        ];
        files = [ (consumer "{ x = features.home.multi; }\n") ];
      };
    }
    {
      # The regression this fixes: `++ stack` instead of `++ below` on brace
      # increments left stale frames underneath, so a nested `{ ... }` inside an
      # interpolation left the scanner believing it was still interpolating —
      # the rest of the line leaked as code and a later string was not stripped.
      name = "scan: nested braces in interpolation stay code, then the string tail is stripped";
      ok =
        let
          # `\$` keeps the dollar literal so Nix does not resolve it first: the
          # scanner sees a real `${ ... }` holding a nested `{ ... }` AND a
          # feature reference, then the string tail after the closing `}`.
          code = lib.scan "a = \"x \${ f { y = 1; } features.nixos.dev } SENTINEL\";\nb = 1;\n";
        in
        # (a) the interpolated reference is code...
        builtins.match ".*features[.]nixos[.]dev.*" code != null
        # (b) ...and the string tail after `}` is still stripped as a string,
        # which also proves the scanner left the string rather than the frame.
        && builtins.match ".*SENTINEL.*" code == null
        && builtins.match ".*b = 1.*" code != null;
    }
    {
      name = "scan: doubly nested interpolation keeps later code";
      ok =
        let
          code = lib.scan "x = \"\${ \${ 1 } + \${ 2 } } end\";\ny = features.nixos.dev;\n";
        in
        builtins.match ".*y = features.nixos.dev.*" code != null;
    }
    {
      name = "scan: block comment splits an identifier with a space";
      ok = builtins.match "foo bar" (lib.scan "foo/* comment */bar") != null;
    }
    {
      name = "scan: block comment hides a reference and does not end at a newline";
      ok =
        let
          code = lib.scan "/* features.nixos.dev\n   still in the comment */\nfeatures.nixos.dev\n";
        in
        # The commented occurrence is gone; the bare one on the last line stays.
        builtins.match ".*still in the comment.*" code == null
        && builtins.match ".*[^/]features[.]nixos[.]dev.*" code != null;
    }
    {
      name = "scan: indented-string escapes do not end the string early";
      ok =
        let
          code = lib.scan "x = ''\n  a '''XLEAK''' and an ''\\t tab INNER\n'';\ny = 1;\n";
        in
        # Under an early termination the body leaks as code, so the sentinel
        # inside the string would surface; correctly lexed it cannot.
        builtins.match ".*XLEAK.*" code == null && builtins.match ".*y = 1.*" code != null;
    }
  ];

  results = map (c: { inherit (c) name ok; }) cases;
  failed = builtins.filter (r: !r.ok) results;
in
if failed == [ ] then
  {
    ok = true;
    passed = builtins.length results;
  }
else
  throw ''
    registry-check-test: the scanner no longer behaves as pinned.

    failing assertions:
      ${builtins.concatStringsSep "\n" (map (r: "  - " + r.name) failed)}
  ''
