# cirruslabs' vanilla Tahoe Packer template, FETCHED at a pinned rev instead of
# vendored (it was a hand-copied ./templates/vanilla-tahoe.pkr.hcl until
# 2026-11-29).
#
#   Source:  github.com/cirruslabs/macos-image-templates
#   Path:    templates/vanilla-tahoe.pkr.hcl
#   Rev:     106c086ffa78a0701dd3301646d9a9be71fe7baf (main, 2026-08-28)
#   License: MIT (cirruslabs/macos-image-templates)
#
# The one local delta: the `ansible` entry is dropped from required_plugins —
# this vanilla build uses only `shell` provisioners, and keeping the
# requirement would force installing a plugin the build never loads.
# `--replace-fail` makes a rev bump whose upstream reshaped that block FAIL
# here instead of silently keeping the requirement.
#
# The output name must end in `.pkr.hcl`: `packer validate`/`build` pick the
# HCL2 parser by extension. Refresh: README.md § "Refreshing the template".
{
  fetchurl,
  runCommand,
}:
let
  rev = "106c086ffa78a0701dd3301646d9a9be71fe7baf";
  upstream = fetchurl {
    url = "https://raw.githubusercontent.com/cirruslabs/macos-image-templates/${rev}/templates/vanilla-tahoe.pkr.hcl";
    hash = "sha256-K+7y9G5gDm82rB3Ccgd7tRVMGuLO6jy6zx6jRi+qZSw=";
  };
in
runCommand "vanilla-tahoe.pkr.hcl"
  {
    # An env var, not an inline '' literal: indented strings strip common
    # leading whitespace, and this block's indentation is part of the match.
    ansibleBlock = "    ansible = {\n      version = \"~> 1\"\n      source  = \"github.com/hashicorp/ansible\"\n    }\n";
  }
  ''
    cp ${upstream} "$out"
    chmod u+w "$out"
    substituteInPlace "$out" --replace-fail "$ansibleBlock" ""
  ''
