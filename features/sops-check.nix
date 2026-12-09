# sops-check.nix — static validation of `sops.secrets` against the ciphertext.
#
# sops-nix's own eval-time check (`validateSopsFiles`) only proves the declared
# FILE exists. A `sops.secrets.<NAME>` whose key is absent from the encrypted
# YAML, or one whose value was accidentally written in plaintext, evaluates green
# and fails at activation — or, worse, never fails and ships a plaintext secret.
# This check reads the ciphertext (which needs no key: `ENC[...]` values are
# inert) and reports both mistakes before a build.
#
# It is a FUNCTOR so the same file works two ways:
#
#   nix eval --json --impure .#nixosConfigurations --apply 'import ./features/sops-check.nix'
#     — the gate. `--impure` is needed for the relative `--apply` import, not for
#     the check: it reads only the evaluated configuration and store paths.
#
#   (import ./features/sops-check.nix).checkSops { ... }
#     — the library form features/sops-check-test.nix drives with fixtures.
#
# WHAT IT DELIBERATELY DOES NOT DO: print, compare or hash any ciphertext value.
# Diagnostics name the FILE and the KEY, never the value — a check that echoes
# secrets into CI logs turns a safety net into a leak (doc/secrets.md).
let
  # The top-level keys of a SOPS YAML document. Only what this repo's secrets
  # use: a flat map of `KEY: ENC[...]` at column 0, plus the `sops:` metadata
  # block. Deliberately not a YAML parser — a parser would have to model anchors,
  # quoting and flow style, and a wrong model here would silently pass a bad file.
  #
  # Returns { keys = [ ... ]; plaintext = [ ... ]; } where `plaintext` are the
  # top-level keys whose value does not start with `ENC[`.
  parseSopsYaml =
    text:
    let
      lines = builtins.filter builtins.isString (builtins.split "\n" text);
      # `KEY:` at the start of a line is a top-level key. Anything indented
      # belongs to the previous value or to a block, and `sops` carries the
      # document metadata, not a secret.
      topKey =
        line:
        let
          m = builtins.match "([A-Za-z0-9_.-]+):(.*)" line;
        in
        if m == null then null else builtins.head m;
      valueOf =
        line:
        let
          m = builtins.match "[A-Za-z0-9_.-]+:(.*)" line;
        in
        if m == null then "" else builtins.head m;
      # Every top-level KEY of the document, in file order, minus `sops` (which
      # holds the metadata block). One line contributes at most one key, so this
      # list is the key set.
      entries = builtins.filter (k: k != null && k != "sops") (map topKey lines);
      isCipher = line: builtins.match "[[:space:]]*ENC[[]..*[]][[:space:]]*" (valueOf line) != null;
      plaintext = builtins.filter (
        k: !isCipher (builtins.head (builtins.filter (l: topKey l == k) lines))
      ) entries;
    in
    {
      keys = entries;
      inherit plaintext;
    };

  # checkSops { secrets, files } -> true | throw.
  #
  # `secrets` is the map from one host's `config.sops.secrets`; `files` maps each
  # sopsFile path (as a string) to its TEXT, so a test can supply fixtures and
  # the gate can supply the store paths' contents.
  checkSops =
    { secrets, files }:
    let
      names = builtins.attrNames secrets;

      # A declaration must name a key the file actually holds, and a YAML file
      # only holds top-level keys — a nested path ("a/b") cannot be resolved by
      # this model, so it is refused rather than guessed at.
      declared =
        name:
        let
          s = secrets.${name};
          key = if s.key != null then s.key else name;
          file = toString s.sopsFile;
        in
        {
          inherit name file;
          inherit key;
          format = s.format;
        };

      parsed = map (
        name:
        let
          d = declared name;
        in
        d
        // {
          keys =
            if builtins.hasAttr d.file files then
              (parseSopsYaml files.${d.file}).keys
            else
              throw "sops-check: ${d.name}: sopsFile ${d.file} was not provided for checking";
        }
      ) names;

      badFormat = builtins.filter (d: d.format != "yaml") parsed;
      # A nested path cannot be resolved by this model (only top-level keys are
      # readable), so it is always also "missing" — the message below says which.
      missing = builtins.filter (d: !builtins.elem d.key d.keys) parsed;
      plaintext = builtins.filter (
        d: builtins.elem d.key (parseSopsYaml files.${d.file}).plaintext
      ) parsed;

      problem =
        what: items: fmt:
        if items == [ ] then "" else "\n  ${what}:\n" + builtins.concatStringsSep "\n" (map fmt items);
    in
    if badFormat != [ ] || missing != [ ] || plaintext != [ ] then
      throw (
        "sops-check: declared secrets and ciphertext disagree."
        + problem "not a yaml secret" badFormat (d: "  - ${d.name} (format ${d.format})")
        + problem "declared but absent from the file" missing (
          d:
          "  - ${d.name}: ${d.key} in ${d.file}"
          + (if builtins.match ".*/.*" d.key != null then " (nested paths are unsupported)" else "")
        )
        + problem "value is not ENC[...] (plaintext leak?)" plaintext (
          d: "  - ${d.name}: ${d.key} in ${d.file}"
        )
        + "\n\nValues are never printed. Fix the key names or re-encrypt:\n  sops secrets/andrea/secrets.yaml\n"
      )
    else
      true;

  # checkConfigs nixosConfigurations -> true | throw.
  #
  # Per host: every declared secret must resolve in its file. Across the whole
  # fleet: every top-level ciphertext key must be declared by at least one host —
  # an undeclared key is ciphertext nobody ships, and after enough of those the
  # file stops describing the fleet.
  checkConfigs =
    {
      nixosConfigurations,
      # Injectable file contents, keyed by path string. The gate omits it (the
      # files come from the read-only store); features/sops-check-test.nix
      # supplies fixtures, so the fleet-level rules are testable without writing
      # anything.
      files ? null,
    }:
    let
      hosts = builtins.attrNames nixosConfigurations;

      # host -> its secrets, skipping a host that declares none (hplaptop).
      perHost = builtins.listToAttrs (
        map (
          host:
          let
            secrets = nixosConfigurations.${host}.config.sops.secrets;
          in
          {
            name = host;
            value = secrets;
          }
        ) hosts
      );

      withSecrets = builtins.filter (h: perHost.${h} != { }) hosts;

      # Every distinct sopsFile a host actually declares, read once, as text.
      # The injected form is narrowed the same way, so an unrelated fixture file
      # in the map cannot masquerade as ciphertext nobody declares.
      referenced = builtins.listToAttrs (
        builtins.concatMap (
          h:
          map (n: {
            name = toString perHost.${h}.${n}.sopsFile;
            value = null;
          }) (builtins.attrNames perHost.${h})
        ) withSecrets
      );
      fileTexts =
        if files != null then
          builtins.listToAttrs (
            map (f: {
              name = f;
              value = files.${f};
            }) (builtins.filter (f: builtins.hasAttr f files) (builtins.attrNames referenced))
          )
        else
          builtins.listToAttrs (
            map (f: {
              name = f;
              value = builtins.readFile f;
            }) (builtins.attrNames referenced)
          );

      # Per-host validation. This is the binding that makes the check bite: it
      # is forced below, so a host whose declaration is missing or plaintext
      # throws before the file-level rule is even reached.
      perHostCheck =
        h:
        checkSops {
          secrets = perHost.${h};
          files = fileTexts;
        };

      perHostOk = builtins.all perHostCheck withSecrets;

      # The file-level rule: union the declared keys per file, then require each
      # top-level ciphertext key to be in that union.
      declaredByFile = builtins.listToAttrs (
        map (f: {
          name = f;
          value = builtins.concatMap (
            h:
            map (n: if perHost.${h}.${n}.key != null then perHost.${h}.${n}.key else n) (
              builtins.filter (n: toString perHost.${h}.${n}.sopsFile == f) (builtins.attrNames perHost.${h})
            )
          ) withSecrets;
        }) (builtins.attrNames fileTexts)
      );

      undeclared = builtins.concatMap (
        f:
        map (k: {
          file = f;
          key = k;
        }) (builtins.filter (k: !builtins.elem k declaredByFile.${f}) (parseSopsYaml fileTexts.${f}).keys)
      ) (builtins.attrNames fileTexts);
    in
    # `seq` on the boolean forces the per-host pass; without it Nix would
    # evaluate this expression lazily and the host-level throws would never run.
    if !builtins.seq perHostOk true then
      throw "sops-check: a host's declared secrets do not match its ciphertext"
    else if undeclared != [ ] then
      throw (
        "sops-check: ciphertext keys no host declares."
        + "\n  undeclared:\n"
        + builtins.concatStringsSep "\n" (map (u: "  - ${u.key} in ${u.file}") undeclared)
        + "\n\nDeclare each in a sops.secrets block or remove it from the file.\n"
      )
    else
      true;
in
{
  # `nix eval .#nixosConfigurations --apply 'import ./features/sops-check.nix'`
  # calls the functor with the configurations only.
  __functor = _: configs: checkConfigs { nixosConfigurations = configs; };
  inherit parseSopsYaml checkSops checkConfigs;
}
