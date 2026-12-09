# registry-check-lib.nix — the pure scanner and registry checker behind
# features/registry-check.nix. Kept separate so the checker's own behaviour can be
# pinned by features/registry-check-test.nix (negative controls included) without
# a second copy of the lexer.
#
# WHY THIS IS NOT A REGEX OVER THE FILES
#
# The obvious implementation — grep the consumer files for "features.nixos.dev"
# — has two silent false-positive modes, and both make the guard pass exactly
# when it is needed:
#
#   1. A COMMENT that mentions the name. This repo comments heavily, so
#      "# features.nixos.dev moved to ..." would count as a consumer.
#   2. A STRING that contains the name — an error message, say.
#
# So the scan strips comments and string contents first and looks at CODE only.
# Nix has no builtin parser (`builtins.parseNixFile` does not exist), so the
# scanner below is a small hand-written one over the file's characters. It
# handles Nix's lexeme forms: `#` line comments, `/* */` block comments,
# double-quoted strings, indented strings (with `'''`, `''$` and `''\` escapes),
# and `${...}` interpolation inside any string — nestable, with `{`/`}` counted.
#
# The scanner errs towards CODE: an expression it cannot classify is treated as
# code, not as a comment. A false "consumer" is a weaker failure than a false
# "orphan", because the latter blocks a legitimate commit.
let
  # ---- lexing ---------------------------------------------------------------

  # A scanner frame. `depth` counts the braces still open, and is meaningful only
  # for `interp` frames.
  frame = kind: depth: { inherit kind depth; };

  # The tokens that change the scanner's state. Order is the whole story:
  #
  #   '''      — an escaped `''` inside an indented string; MUST precede `''`,
  #              or the string ends two characters early.
  #   ''\\.    — an escaped character inside an indented string (`''\n`, `''\$`);
  #              likewise ahead of `''`.
  #   ''\\$    — the escape for a literal `$`.
  #   ''\\\\   — the escape for a literal `\\`.
  #   ''       — open or close an indented string.
  #   \\.      — a backslash escape in a double-quoted string.
  #   [\\"]    — a double quote. Inside a bracket expression a backslash is
  #              LITERAL, so this set is `\` or `"`; a bare backslash is then a
  #              token the code state drops, which loses nothing.
  #   [#]      — line comment.
  #   [/][*]   — block comment open; `[*][/]` its close. Bracketed so neither
  #              needs escaping, and a lone `/` stays ordinary text.
  #   [$][{]   — interpolation open.
  #   [{] [}]  — brace, counted only inside an interpolation.
  #
  # The brackets in `[\\"]`, `[#]` and `[$][{]` are not decoration: Nix's regex
  # engine is POSIX ERE, where `\{` and `\}` are not escapes at all, and `\\`
  # outside brackets means one literal backslash — hence `\\.` for "backslash
  # then anything".
  delimiter = "('''|''\\\\.|''\\$|''\\\\\\\\|''|\\\\.|[\\\"]|[#]|[/][*]|[*][/]|[$][{]|[{]|[}])";

  # `builtins.split` with a capture group returns
  #   [ segment, [ group, null ], segment, [ group, null ], … ]
  # so the pieces of a file are the even-indexed segments interleaved with the
  # odd-indexed groups.
  pieces =
    text:
    let
      raw = builtins.split delimiter text;
      n = builtins.length raw;
      count = (n + 1) / 2;
    in
    builtins.concatMap (
      i:
      let
        segment = builtins.elemAt raw (i * 2);
        group = if i * 2 + 1 < n then builtins.elemAt raw (i * 2 + 1) else [ ];
      in
      (
        if segment == "" then
          [ ]
        else
          [
            {
              kind = "text";
              value = segment;
            }
          ]
      )
      ++ (
        if group == [ ] then
          [ ]
        else
          [
            {
              kind = "delim";
              value = builtins.head group;
            }
          ]
      )
    ) (builtins.genList (i: i) count);

  # The scanner. The state is a stack of frames, innermost first:
  #
  #   code      — ordinary code (top level)
  #   dq        — inside a "..." string
  #   ind       — inside a ''...'' string
  #   interp    — inside ${...}; `depth` counts the braces still open
  #   comment   — inside a # comment, which ends at the next newline
  #   bcomment  — inside a /* */ block comment
  #
  # The result is the file's CODE: comments and string contents removed, so only
  # attribute paths that Nix would actually evaluate remain. `code` and `interp`
  # share one branch — they differ only in what `{`/`}` mean — so the four
  # transitions that open a comment or string cannot drift between them.
  scan =
    text:
    let
      step =
        ps: stack: acc:
        if ps == [ ] then
          builtins.concatStringsSep "" acc
        else
          let
            piece = builtins.head ps;
            rest = builtins.tail ps;
            top = if stack == [ ] then frame "code" 0 else builtins.head stack;
            below = if stack == [ ] then [ ] else builtins.tail stack;
            push = fr: step rest ([ fr ] ++ stack);
          in
          if piece.kind == "text" then
            if top.kind == "comment" then
              # A comment runs to the end of the line; the rest of the text
              # piece after that newline is code again.
              #
              # `builtins.split` always interleaves empty lists for its capture
              # groups — even with no group in the pattern — so the segments have
              # to be filtered back out before they can be joined. The join is
              # bound to a name first: a two-argument builtin called directly
              # inside a list literal is parsed as a partial application, which
              # is a function, not a string.
              let
                lines = builtins.filter builtins.isString (builtins.split "\n" piece.value);
                after_ = builtins.concatStringsSep "\n" (builtins.tail lines);
              in
              if builtins.length lines == 1 then
                step rest stack acc
              else
                step rest below (acc ++ [ ("\n" + after_) ])
            else if top.kind == "dq" || top.kind == "ind" || top.kind == "bcomment" then
              step rest stack acc
            else
              step rest stack (acc ++ [ piece.value ])
          else
            let
              d = piece.value;
            in
            if top.kind == "comment" then
              # Delimiters inside a comment are just text.
              step rest stack acc
            else if top.kind == "bcomment" then
              # The space keeps the tokens on either side of a removed comment
              # from gluing into a longer identifier.
              if d == "*/" then step rest below (acc ++ [ " " ]) else step rest stack acc
            else if top.kind == "dq" then
              if d == "\"" then
                step rest below acc
              else if d == "\${" then
                push (frame "interp" 1) acc
              else
                step rest stack acc
            else if top.kind == "ind" then
              if d == "''" then
                step rest below acc
              else if d == "\${" then
                push (frame "interp" 1) acc
              else
                step rest stack acc
            else if d == "#" then
              push (frame "comment" 0) acc
            else if d == "/*" then
              push (frame "bcomment" 0) acc
            else if d == "\"" then
              push (frame "dq" 0) acc
            else if d == "''" then
              push (frame "ind" 0) acc
            else if d == "\${" then
              push (frame "interp" 1) acc
            else if d == "{" && top.kind == "interp" then
              # Replace the top frame: `[ frame … ] ++ stack` would leave the
              # old depth underneath and corrupt every later brace count.
              step rest ([ (frame "interp" (top.depth + 1)) ] ++ below) (acc ++ [ "{" ])
            else if d == "}" && top.kind == "interp" then
              if top.depth == 1 then
                step rest below (acc ++ [ "}" ])
              else
                step rest ([ (frame "interp" (top.depth - 1)) ] ++ below) (acc ++ [ "}" ])
            else if d == "{" || d == "}" then
              step rest stack (acc ++ [ d ])
            else
              # An escape (`\\.`) or an indented-string escape: it changes no
              # state and contributes no code.
              step rest stack acc;
    in
    step (pieces text) [ ] [ ];

  # ---- file discovery -------------------------------------------------------

  # The .nix files of a directory, recursively. `disk-config.nix` is included on
  # purpose: bootstrap.sh fetches it by literal URL, but it is still a NixOS
  # module file, and a host may import from it like any other.
  nixFilesIn =
    dir:
    let
      listing = builtins.readDir dir;
      names = builtins.attrNames listing;
      isDir = n: listing.${n} == "directory";
      subdirs = map (n: dir + "/${n}") (builtins.filter isDir names);
      files = map (n: dir + "/${n}") (builtins.filter (n: !isDir n) names);
    in
    builtins.filter (f: builtins.match ".*[.]nix$" (builtins.baseNameOf f) != null) files
    ++ builtins.concatMap nixFilesIn subdirs;

  # ---- the checker ----------------------------------------------------------

  # A registry reference in code is an attribute path ending in the feature's
  # class and name. Two spellings are in use, and one pattern covers both:
  #
  #   features.nixos.dev      — the `let` binding form
  #   ).nixos.niri            — the inline import form, i.e.
  #                             (import ../../features/registry.nix).nixos.niri
  #
  # The name must end at a non-identifier character, so `features.nixos.dev`
  # does not match the name `developer` — and `'` counts as an identifier
  # character, so the distinct entries `dev` and `dev'` cannot match each other.
  # It must not be preceded by a path separator either, so
  # `./features/dev/nixos.nix` never counts as a reference to the `dev` feature.
  referencePattern = cls: name: ".*\\." + cls + "\\." + name + "([^A-Za-z0-9_'-]|$).*";

  # A consumer file, with its text read once and its code scanned at most once.
  # `code` is a lazy attribute: it is not computed until a match needs it, and
  # then only once per file — the raw-text pre-filter below is sound because
  # stripping comments and strings can only remove occurrences, never add them.
  #
  # A path is read from disk; an attrset is taken as an in-memory fixture
  # (`{ label, text }`), which is how features/registry-check-test.nix drives
  # this without writing files.
  normalize =
    f:
    if builtins.isAttrs f then
      f
    else
      {
        label = toString f;
        text = builtins.readFile f;
      };

  checkRegistry =
    {
      registry,
      files,
    }:
    let
      fileData = map (
        f:
        let
          d = normalize f;
        in
        {
          inherit (d) label text;
          code = scan d.text;
        }
      ) files;

      isConsumed =
        cls: name:
        let
          pattern = referencePattern cls name;
        in
        builtins.any (
          f: builtins.match pattern f.text != null && builtins.match pattern f.code != null
        ) fileData;

      classNames = builtins.attrNames registry;

      entries = builtins.concatLists (
        map (cls: map (name: { inherit cls name; }) (builtins.attrNames registry.${cls})) classNames
      );

      consumed = builtins.filter (e: isConsumed e.cls e.name) entries;
      orphaned = builtins.filter (e: !isConsumed e.cls e.name) entries;

      # A registry entry must be a PATH, or a list of paths. A module — or a
      # deferredModule, or a wrapper — adds a level to the import graph, which
      # reorders the list-valued contributions and moves drvPaths. That is the
      # failure this registry's shape exists to avoid (doc/dendritic-pattern.md),
      # so it is checked mechanically rather than left to review.
      isPathEntry = v: builtins.isPath v;
      isPathList = v: builtins.isList v && builtins.all isPathEntry v;

      badShape = builtins.filter (e: !(isPathEntry e.value || isPathList e.value)) (
        builtins.concatLists (
          map (
            cls:
            map (name: {
              inherit cls name;
              value = registry.${cls}.${name};
            }) (builtins.attrNames registry.${cls})
          ) classNames
        )
      );

      ok = orphaned == [ ] && badShape == [ ];

      label = e: "${e.cls}.${e.name}";
    in
    if ok then
      {
        ok = true;
        orphaned = [ ];
        consumed = map label consumed;
        badShape = [ ];
        entries = builtins.length entries;
        consumerFiles = map (f: f.label) fileData;
      }
    else
      throw ''
        registry-check: the registry and its consumers disagree.

        orphaned (registered, but named by no consumer):
          ${
            if orphaned == [ ] then
              "  (none)"
            else
              builtins.concatStringsSep "\n" (map (e: "  - " + label e) orphaned)
          }
        not a path (a module here would add a level to the import graph):
          ${
            if badShape == [ ] then
              "  (none)"
            else
              builtins.concatStringsSep "\n" (map (e: "  - " + label e) badShape)
          }

        Every registry entry must be named by a consumer — `features.<class>.<name>`
        in a let binding, or `).<class>.<name>` in an inline import. deadnix cannot
        see an unused attrset entry, which is why this check exists.
      '';
in
{
  inherit scan nixFilesIn checkRegistry;
}
