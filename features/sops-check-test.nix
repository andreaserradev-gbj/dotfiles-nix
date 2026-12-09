# sops-check-test.nix — negative controls for features/sops-check.nix.
#
# As with registry-check-test.nix, a passing report proves nothing on its own:
# each case states the bad input and asserts the checker REFUSES it. Values here
# are synthetic `ENC[...]` placeholders — no real ciphertext, and nothing in this
# file needs a key.
#
# Run it as:
#
#   nix eval --json --impure --expr 'import ./features/sops-check-test.nix'
let
  lib = import ./sops-check.nix;

  secret =
    {
      file,
      key ? null,
      format ? "yaml",
    }:
    {
      inherit key format;
      sopsFile = file;
      path = "/run/secrets/x";
    };

  f = "/fixture/secrets.yaml";

  # Fleet-level fixtures: `checkConfigs` normally reads each sopsFile from disk,
  # but takes an injected path->text map, so these cases need no files at all.
  fixtureText = "ALPHA: ENC[AES256_GCM,data:aaa,type:str]\nBETA: ENC[AES256_GCM,data:bbb,type:str]\n";
  orphanText = "ALPHA: ENC[AES256_GCM,data:aaa,type:str]\nORPHAN: ENC[AES256_GCM,data:b,type:str]\n";
  fixturePath = "/fixture/a.yaml";
  orphanPath = "/fixture/b.yaml";
  fixtureFile = fixturePath;
  orphanFile = orphanPath;
  texts = {
    ${fixturePath} = fixtureText;
    ${orphanPath} = orphanText;
  };
  hostWith = file: keys: {
    config.sops.secrets = builtins.listToAttrs (
      map (k: {
        name = k;
        value = {
          key = null;
          format = "yaml";
          sopsFile = file;
        };
      }) keys
    );
  };

  # checkFleet { hosts, texts } — the fleet rules with injected file contents.
  checkFleet =
    { hosts, texts }:
    (builtins.tryEval (
      builtins.deepSeq (lib.checkConfigs {
        nixosConfigurations = hosts;
        files = texts;
      }) true
    )).success;

  # accepted { secrets, files } -> true when the checker ACCEPTED the fixture.
  accepted =
    { secrets, files }:
    (builtins.tryEval (builtins.deepSeq (lib.checkSops { inherit secrets files; }) true)).success;

  refused = args: !(accepted args);

  # A valid two-key document plus a host that declares both.
  goodYaml = ''
    ALPHA: ENC[AES256_GCM,data:aaa,type:str]
    BETA: ENC[AES256_GCM,data:bbb,type:str]
    sops:
        age:
            - recipient: age1xyz
              enc: |
                -----BEGIN AGE ENCRYPTED FILE-----
                ENC[AES256_GCM,data:ccc,type:str]
                -----END AGE ENCRYPTED FILE-----
        lastmodified: "2026-01-01T00:00:00Z"
  '';

  goodSecrets = {
    ALPHA = secret { file = f; };
    BETA = secret { file = f; };
  };

  cases = [
    {
      name = "accept: every declared key present and ENC[...]";
      ok = accepted {
        secrets = goodSecrets;
        files = {
          ${f} = goodYaml;
        };
      };
    }
    {
      name = "accept: a host declaring nothing (hplaptop)";
      ok = accepted {
        secrets = { };
        files = {
          ${f} = goodYaml;
        };
      };
    }
    {
      name = "reject: declared key missing from the file";
      ok = refused {
        secrets = goodSecrets // {
          GAMMA = secret { file = f; };
        };
        files = {
          ${f} = goodYaml;
        };
      };
    }
    {
      name = "reject: plaintext value (no ENC[...])";
      ok = refused {
        secrets = goodSecrets;
        files = {
          ${f} = ''
            ALPHA: ENC[AES256_GCM,data:aaa,type:str]
            BETA: literally-not-encrypted
            sops:
                lastmodified: "2026-01-01T00:00:00Z"
          '';
        };
      };
    }
    {
      name = "reject: nested key path";
      ok = refused {
        secrets = {
          ALPHA = secret {
            file = f;
            key = "nested/ALPHA";
          };
        };
        files = {
          ${f} = goodYaml;
        };
      };
    }
    {
      name = "reject: non-yaml format";
      ok = refused {
        secrets = {
          ALPHA = secret {
            file = f;
            format = "json";
          };
        };
        files = {
          ${f} = goodYaml;
        };
      };
    }
    {
      name = "accept: custom key mapping to an existing key";
      ok = accepted {
        secrets = {
          aliased = secret {
            file = f;
            key = "ALPHA";
          };
        };
        files = {
          ${f} = goodYaml;
        };
      };
    }
    {
      name = "accept: union across two hosts sharing one file";
      ok =
        accepted {
          secrets = goodSecrets;
          files = {
            ${f} = goodYaml;
          };
        }
        && accepted {
          secrets = {
            ALPHA = secret { file = f; };
          };
          files = {
            ${f} = goodYaml;
          };
        };
    }
    {
      name = "parseSopsYaml: sops metadata block is not a secret";
      ok =
        (lib.parseSopsYaml goodYaml).keys == [
          "ALPHA"
          "BETA"
        ];
    }
    {
      name = "parseSopsYaml: a plaintext top-level key is reported";
      ok =
        (lib.parseSopsYaml ''
          ALPHA: ENC[AES256_GCM,data:aaa,type:str]
          BETA: plaintext-value
        '').plaintext == [ "BETA" ];
    }
    {
      name = "accept: fleet with a host declaring nothing and a shared file";
      ok = checkFleet {
        hosts = {
          g = hostWith fixtureFile [
            "ALPHA"
            "BETA"
          ];
          laptop = hostWith fixtureFile [ ];
        };
        inherit texts;
      };
    }
    {
      name = "reject: ciphertext key no host declares";
      ok =
        !(checkFleet {
          hosts = {
            g = hostWith orphanFile [ "ALPHA" ];
          };
          inherit texts;
        });
    }
    {
      name = "accept: a key declared by only one of two hosts";
      ok = checkFleet {
        hosts = {
          g = hostWith fixtureFile [ "ALPHA" ];
          k = hostWith fixtureFile [ "BETA" ];
        };
        inherit texts;
      };
    }
    {
      # The file holds exactly what this host declares, so ONLY the per-host pass
      # can refuse it — a fleet rule that skipped the per-host check would pass.
      name = "reject: plaintext value even when the key set matches exactly";
      ok =
        !(checkFleet {
          hosts = {
            g = hostWith "/fixture/c.yaml" [ "ALPHA" ];
          };
          texts = {
            "/fixture/c.yaml" = "ALPHA: not-encrypted\n";
          };
        });
    }
    {
      name = "reject: declared key absent from a single-host file";
      ok =
        !(checkFleet {
          hosts = {
            g = hostWith "/fixture/d.yaml" [
              "ALPHA"
              "MISSING"
            ];
          };
          texts = {
            "/fixture/d.yaml" = "ALPHA: ENC[AES256_GCM,data:a,type:str]\n";
          };
        });
    }
    {
      name = "parseSopsYaml: indented keys are not top-level";
      ok =
        (lib.parseSopsYaml ''
          ALPHA: ENC[AES256_GCM,data:aaa,type:str]
          sops:
              sh: ENC[AES256_GCM,data:ddd,type:str]
        '').keys == [ "ALPHA" ];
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
    sops-check-test: the checker no longer behaves as pinned.

    failing assertions:
      ${builtins.concatStringsSep "\n" (map (r: "  - " + r.name) failed)}
  ''
