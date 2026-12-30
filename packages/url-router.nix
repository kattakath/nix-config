# The URL Router .app: a ~40-line AppKit shim (url-router/main.m) that LaunchServices hands
# URLs and files to, plus an Info.plist generated from modules/home/url-router.nix's map.
# It ferries each URL to `dispatcher` as one argv entry; the dispatcher validates and routes.
#
# Rejected: Platypus (Homebrew cask, auto_updates, apps authored in its GUI: not pinned or
# declarative) and SwiftDefaultApps (a GUI prefs pane; it only picks handlers, never runs a
# script). A shell-script .app cannot work: a URL arrives as an Apple event, not as argv.
{
  lib,
  stdenv,
  writeText,
  dispatcher,
  schemes,
  # [ { uti; extensions; description; } ] — files the router opens (it declares the UTI too,
  # so the claim survives the app that first registered it being removed).
  documentTypes ? [ ],
}:
let
  bundleId = "org.nix-config.url-router";
  plist = lib.generators.toPlist { escape = true; } {
    CFBundleIdentifier = bundleId;
    CFBundleName = "URL Router";
    CFBundleDisplayName = "URL Router";
    CFBundleExecutable = "url-router";
    CFBundlePackageType = "APPL";
    CFBundleVersion = "1";
    CFBundleShortVersionString = "1";
    LSMinimumSystemVersion = "13.0";
    LSUIElement = true;
    # The EXECUTABLE, not the derivation's directory: posix_spawn of a directory is EACCES.
    URLRouterDispatcher = lib.getExe dispatcher;
    CFBundleURLTypes = [
      {
        CFBundleURLName = bundleId;
        CFBundleURLSchemes = schemes;
      }
    ];
    CFBundleDocumentTypes = map (d: {
      CFBundleTypeName = d.description;
      CFBundleTypeRole = "Viewer";
      LSHandlerRank = "Alternate";
      LSItemContentTypes = [ d.uti ];
    }) documentTypes;
    UTImportedTypeDeclarations = map (d: {
      UTTypeIdentifier = d.uti;
      UTTypeDescription = d.description;
      UTTypeConformsTo = [ "public.data" ];
      UTTypeTagSpecification."public.filename-extension" = d.extensions;
    }) documentTypes;
  };
in
stdenv.mkDerivation {
  pname = "url-router";
  version = "1";
  src = ./url-router;
  buildPhase = ''
    runHook preBuild
    $CC -O2 -fobjc-arc -framework AppKit -framework CoreServices main.m -o url-router
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    app="$out/Applications/URL Router.app/Contents"
    mkdir -p "$app/MacOS"
    install -m 0755 url-router "$app/MacOS/url-router"
    cp ${writeText "Info.plist" plist} "$app/Info.plist"
    runHook postInstall
  '';
  passthru = { inherit bundleId; };
  meta = {
    description = "Background app that routes URL schemes and files to Nix-declared handlers";
    platforms = lib.platforms.darwin;
  };
}
