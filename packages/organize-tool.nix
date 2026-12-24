# organize-tool — rule-based file automation (MIT, github.com/tfeldmann/organize). nixpkgs has
# no package for it (checked 2026-12-23 on this flake's pin: `nix search nixpkgs '^organize'`
# and the NixOS package search both empty), so this builds the published wheel, the shape of
# packages/smart-importer.nix.
#
# The WHEEL, not the sdist: the project is pure Python (`py3-none-any`), so the wheel is the
# exact artefact PyPI serves. Both hashes below were checked against PyPI's published sha256
# digests (organize_tool 41a4df17…773e, simplematch e7b898e1…7237) before pinning.
#
# Two declared dependencies are not in nixpkgs:
#   simplematch  a tiny pure-Python matcher, imported at module load (filters/name.py), so it
#                is built here from its own wheel.
#   macos-tags   darwin-only, and imported LAZILY inside the macos_tags filter/action only
#                (organize/filters/macos_tags.py imports it in the function body). It is
#                dropped: nothing this fleet runs uses that filter, and a config that did
#                would fail loudly with ImportError. The drive-organize-audit check runs the
#                real binary on darwin, which proves the module tree loads without it.
# exifread (==3.5.1) and rich (<=15.0.0) are pinned at nixpkgs' current versions; they are
# relaxed so a nixpkgs bump does not break the build over a ceiling.
#
# Consumer: packages/drive-organize-audit.nix (report-only `organize sim`).
{
  lib,
  buildPythonApplication,
  buildPythonPackage,
  fetchPypi,
  arrow,
  docopt-ng,
  docx2txt,
  exifread,
  jinja2,
  natsort,
  pdfminer-six,
  platformdirs,
  pydantic,
  pyyaml,
  rich,
  send2trash,
}:
let
  simplematch = buildPythonPackage rec {
    pname = "simplematch";
    version = "1.4";
    format = "wheel";
    src = fetchPypi {
      inherit pname version format;
      dist = "py3";
      python = "py3";
      hash = "sha256-57iY4XS8EcO93Bse42qdcN2WA3KVg3qHkZUFLJIQcjc=";
    };
    pythonImportsCheck = [ "simplematch" ];
    meta = {
      description = "Minimal, super readable string pattern matching";
      homepage = "https://github.com/tfeldmann/simplematch";
      license = lib.licenses.mit;
    };
  };
in
buildPythonApplication rec {
  pname = "organize_tool";
  version = "3.4.0";
  format = "wheel";

  src = fetchPypi {
    inherit pname version format;
    dist = "py3";
    python = "py3";
    hash = "sha256-QaTfF6fNWEir5qrGwt4mNSUjBQHBT63Cr1jUH/Ludz4=";
  };

  dependencies = [
    arrow
    docopt-ng
    docx2txt
    exifread
    jinja2
    natsort
    pdfminer-six
    platformdirs
    pydantic
    pyyaml
    rich
    send2trash
    simplematch
  ];

  pythonRemoveDeps = [ "macos-tags" ];
  pythonRelaxDeps = [
    "exifread"
    "rich"
    "send2trash"
  ];

  pythonImportsCheck = [ "organize.cli" ];

  meta = {
    description = "The file management automation tool";
    homepage = "https://github.com/tfeldmann/organize";
    license = lib.licenses.mit;
    mainProgram = "organize";
  };
}
