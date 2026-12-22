# Google's chrome-devtools-mcp, from its npm RELEASE tarball (operator decision 2026-12-22).
# Not in nixpkgs (searched 2026-12-22). The release is a self-contained bundle (no runtime
# dependencies; it runs with no node_modules), pinned by the registry's own sha512
# integrity, so this is byte-identical to what `npx -y chrome-devtools-mcp@<v>` ran, with no
# fetch at run time. Rejected: buildNpmPackage from source. Its `prepare` git-clones
# devtools-frontend over the network (forbidden in the sandbox) and it builds with Chromium's
# gn + ninja. The update nag is off (CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS: this pin is the
# update path), and so are usage statistics.
{
  lib,
  stdenvNoCC,
  fetchurl,
  makeWrapper,
  nodejs_22,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "chrome-devtools-mcp";
  version = "1.13.0";
  src = fetchurl {
    url = "https://registry.npmjs.org/chrome-devtools-mcp/-/chrome-devtools-mcp-${finalAttrs.version}.tgz";
    hash = "sha512-Yf4qhS0+2oo7c+gOySMDHQt4ZL/yKXG2Mxxzjk0gcArINtcQ3tLiQVzAW6g2nsyQzAGhkcLwWWBAtlx3Bg+Spg==";
  };
  nativeBuildInputs = [ makeWrapper ];
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib/chrome-devtools-mcp" "$out/bin"
    cp -r . "$out/lib/chrome-devtools-mcp"
    makeWrapper ${lib.getExe nodejs_22} "$out/bin/chrome-devtools-mcp" \
      --add-flags "$out/lib/chrome-devtools-mcp/out/Default/gen/src/bin/chrome-devtools-mcp.js" \
      --add-flags --no-usage-statistics \
      --set CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS 1
    runHook postInstall
  '';
  meta = {
    description = "Chrome DevTools for coding agents (MCP server)";
    homepage = "https://github.com/ChromeDevTools/chrome-devtools-mcp";
    license = lib.licenses.asl20;
    mainProgram = "chrome-devtools-mcp";
  };
})
