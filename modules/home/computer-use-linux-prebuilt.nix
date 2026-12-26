{
  lib,
  stdenvNoCC,
  fetchurl,
}:
# Static musl prebuilt binaries from agent-sh/computer-use-linux.
let
  version = "0.7.77";
  baseUrl = "https://github.com/agent-sh/computer-use-linux/releases/download/v${version}";

  mainBin = fetchurl {
    url = "${baseUrl}/computer-use-linux-x86_64-unknown-linux-musl";
    hash = "sha256-qqft0vZAzpeBk2OvctnQq3/7yaxi8f8TLbxY9jzsqws=";
  };

  indicatorBin = fetchurl {
    url = "${baseUrl}/computer-use-linux-indicator-x86_64-unknown-linux-musl";
    hash = "sha256-eNvwRpTF2xYVG6q7O2ydFxvZvIBoWzdk4ZLDdckwxTk=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "computer-use-linux";
  inherit version;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 ${mainBin} "$out/bin/computer-use-linux"
    install -Dm755 ${indicatorBin} "$out/bin/computer-use-linux-indicator"
    runHook postInstall
  '';

  meta = {
    description = "Native Linux desktop control MCP server and CLI (upstream static musl binaries)";
    homepage = "https://github.com/agent-sh/computer-use-linux";
    license = lib.licenses.mit;
    mainProgram = "computer-use-linux";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
