# home-manager module: local.rag.ollama
#
# The EMBEDDING half of the local RAG stack, as DATA only. It does NOT serve Ollama
# and does NOT pull models: the one `ollama serve` on this fleet is the machine-wide
# `local.ollamaDaemon` (modules/darwin/ollama-daemon.nix), and its `pullMissing` is the
# one pull mechanism (as root, into the shared store; modules/home/default.nix asserts
# the daemon lists `embedModel`). This module owns the EMBED model's name and dimension,
# which `local.rag.pgvector` (./pgvector-local.nix) reads for its in-DB `embed()`
# function (Ollama over loopback HTTP; nothing in a pgvector store can generate
# embeddings on its own).
#
# There is no switch and no config: importing it adds two options and nothing else.
# A per-user pull agent behind `enable` was retired 2026-12-30 (hygiene NH-B-dual-path):
# no host enabled it, and enabling it beside `pullMissing` pulls one model twice.
# Restore it from git history if a host ever runs a server that does not pull.
{ lib, ... }:
{
  options.local.rag.ollama = {
    embedModel = lib.mkOption {
      type = lib.types.str;
      default = "nomic-embed-text";
      description = ''
        Ollama model used for embeddings; the server must have it pulled (on this
        fleet, `local.ollamaDaemon.models` with `pullMissing`). Must match
        `local.rag.ollama.embedDim` below — `nomic-embed-text` is 768-dim.
      '';
    };

    embedDim = lib.mkOption {
      type = lib.types.int;
      default = 768;
      description = ''
        Output dimension of `embedModel`. Consumed by
        `local.rag.pgvector` to size the `vector(...)` column — must match
        the model above, or `embed()` calls will fail with a dimension
        mismatch.
      '';
    };
  };
}
