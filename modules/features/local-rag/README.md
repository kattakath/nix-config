# local-rag

A local-first RAG (retrieval-augmented generation) stack for macOS, declared as
home-manager `launchd` user agents: a loopback-only **Postgres + pgvector +
pgsql-http**, and a one-shot agent that pulls the embed model into a loopback-only
**Ollama** it does not serve (on this fleet, the machine-wide `local.ollamaDaemon`). Bootstrap SQL wires them together
with an in-DB `public.embed(text)` `SECURITY DEFINER` function that calls
Ollama over loopback HTTP, plus a `public.docs` table (content + jsonb
metadata + a vector column) and an HNSW cosine index — so ingest and retrieval
are both **plain SQL**:

```sql
INSERT INTO docs (content, embedding) VALUES ($1, embed($1));
SELECT content, metadata FROM docs ORDER BY embedding <=> embed($2) LIMIT 8;
```

No API key, no vector-DB client library, nothing leaves the machine.

> **On this fleet, the RAG corpus no longer lives here (2026-11-19).** It moved to a private
> Cloudflare AI Search instance ([`infra/cloudflare/ai-search.nix`](../../../infra/cloudflare/ai-search.nix),
> stack `cf-ai-search`) so retrieval works on every Claude surface. This store keeps the
> frozen pre-migration copy, read-only, and the IRCC bot's LangGraph checkpoints. The
> capsule itself is unchanged and still fully local.

> **Provenance.** This was `github.com/kattakath/nix-local-rag`, a standalone MIT
> flake, until ADR-002 ([`docs/monoflake-capsule-adr.md`](../../../docs/monoflake-capsule-adr.md))
> collapsed the seven satellites into this repo as *capsules* — this was the last
> of them. The code arrived by plain copy; the git history stays in the archived
> origin repo. MIT © Ismail Kattakath.

## Prerequisites

- **macOS on Apple Silicon** (`aarch64-darwin`) — the modules declare
  `launchd.agents`, macOS's user-agent mechanism.
- **Nix** with flakes enabled (`experimental-features = nix-command flakes`).
- **[home-manager](https://github.com/nix-community/home-manager)**.
- Disk space for the Ollama embed model (a few hundred MB for
  `nomic-embed-text`, more for larger models) and whatever corpus you ingest.

## How it is wired here

There is no input to add and no flake to fetch. The capsule's
[`flake-module.nix`](./flake-module.nix) registers both modules as one
`capsuleModules.homeManager.local-rag`; `modules/parts/compose.nix` threads that
through `extraSpecialArgs` as `localRagModule`, and `modules/home/default.nix`
imports it **unconditionally** and enables the postgres half on `macos` only:

```nix
local.rag.pgvector.enable = isMacosHost;
```

`local.rag.ollama` is options only (the embed model's name and dimension): the
machine-wide `local.ollamaDaemon.pullMissing` pulls the embed model, and
`modules/home/default.nix` asserts the daemon's `models` list carries it. Its old
per-user pull agent retired 2026-12-30.

`local.rag.pgvector` gates its `config` on `enable && isDarwin`, so the import is a
clean no-op on `raspberry`/`nixos`. Separately, `checks.<system>.local-rag-inert`
proves an unset switch is inert, `home.packages` included. There is
deliberately **no** third `programs.localRag.enable` wrapping them (ADR-002 §4:
a consumer that wants only the embedding half must keep being able to say so).

To use the two halves separately, import `./ollama-local.nix` or
`./pgvector-local.nix` — the latter imports the former, so it is standalone.

## Options

Both default to loopback-only, no auth needed:

```nix
{
  local.rag.ollama = {
    enable = true;
    # embedModel = "nomic-embed-text";  # default, 768-dim
    # embedDim = 768;           # must match embedModel's output dimension
  };

  # The capsule serves no Ollama; it reads the server's coordinates from
  # home-manager's own `services.ollama` (whose `enable` it leaves off):
  # services.ollama = {
  #   host = "127.0.0.1";       # default
  #   port = 11434;             # default
  # };

  local.rag.pgvector = {
    enable = true;
    # port = 5433;              # default; off 5432 to dodge a Homebrew postgres
    # role = "mcp";             # default; owns `db`, no rights elsewhere
    # db = "ragdb";             # default
    # dataDir = "${config.home.homeDirectory}/.local/share/postgres-pgvector"; # default
  };
}
```

`pgvectorLocal` single-sources Ollama's coordinates into its bootstrap SQL (the
embed function's URL and the `vector(...)` column width), so it's enough to
change them in one place: `services.ollama`'s `host`/`port` for the URL,
`ollamaLocal`'s `embedModel`/`embedDim` for the model and column width. The
`pgvectorLocal` module imports `ollamaLocal` itself, so it evaluates standalone
even if you only reference the postgres module directly — but `embed()` needs an
Ollama server at those coordinates, with the model present (pulled by
`ollamaLocal.enable = true`, or by the server's own pull job), to actually have
something to call at runtime.

## Usage

Once the agents are running (`launchctl list | grep -E 'ollama|postgres-pgvector'`),
connect with any Postgres client — `psql`, a script, or your own MCP
`postgres` server — using `config.local.rag.pgvector.databaseUri`
(read-only, computed from `role`/`port`/`db`; no secret in it, trust auth on
127.0.0.1):

```sh
psql "$(nix eval --raw .#darwinConfigurations.macos.config.home-manager.users.<you>.local.rag.pgvector.databaseUri)"
```

or just hardcode the default shape: `postgresql://mcp@127.0.0.1:5433/ragdb`.

**This capsule does not wire the URI into an MCP server for you** — that
decoupling is deliberate (see below). In this fleet `modules/home/plugin-mcp.nix` does it,
as the `postgres` launcher's `DATABASE_URI`; anywhere else, point your own tool at it.

```sql
-- ingest
INSERT INTO docs (content, metadata, embedding)
VALUES ($1, $2::jsonb, embed($1));

-- retrieve
SELECT content, metadata, 1 - (embedding <=> embed($1)) AS similarity
FROM docs
ORDER BY embedding <=> embed($1)
LIMIT 8;
```

## Security model

- **Loopback-only binds.** Postgres is hard-bound to `127.0.0.1` — there is no
  `host` option to widen it. Ollama binds its configured `host`, default
  `127.0.0.1`; widening that one is on you.
- **Role/db lockdown.** Postgres's superuser (the macOS login user, created by
  `initdb`) is reachable only over the local Unix socket via `peer` auth. Over
  TCP, only the dedicated `role` may connect, only to `db`, via `trust` (no
  password needed because nothing untrusted can reach loopback Postgres
  without already being a process on your Mac). `role` owns `db` and has no
  rights anywhere else — a compromised consumer's blast radius is exactly that
  one database.
- **`SECURITY DEFINER` embed().** The `http` extension (which can make
  arbitrary outbound HTTP calls) lives in a private `ext` schema that `role`
  has **no** access to. `role` only sees `public.embed(text)`, a fixed-URL
  wrapper — so SQL-injectable or LLM-generated queries running as `role`
  cannot be tricked into arbitrary HTTP via `ext.http_post` directly.
- **No secrets anywhere.** Nothing here needs a password, API key, or token —
  that's what makes emitting `databaseUri` into the Nix store safe. If you
  widen `host` past loopback, you've left this model; add your own auth.

## Used in production

This backs the `postgres` MCP server on `macos`. `modules/home/plugin-mcp.nix`
hands that server `local.rag.pgvector.databaseUri` as `plainEnv.DATABASE_URI` —
one string, and the path the local RAG store (`ragdb`) has to Claude
Code's tool layer. Since 2026-10-02 it is no longer the *only* path: the same
option is also exported as the `RAGDB_URI` session variable, for plain shell
consumers (a `psql` script) that cannot read a Nix option.
`checks/module-evaluations.nix` pins **both** to the same literal, so a
port/role/db rename fails a check rather than quietly returning zero rows — or
desyncing the two exports.

The [`rag` skill](https://github.com/kattakath/skills/tree/main/plugins/rag/skills/rag)
is how an AI coding agent
is taught to use the resulting `embed()`/`docs` interface.

It travelled out and back: extracted from this repo on 2026-08 (the last
pre-extraction, MCP-coupled versions were `modules/shared/postgres-pgvector.nix`
and `modules/shared/ollama.nix`, at commit `9e314419`), and absorbed again by
ADR-002 wave 6. It was the only satellite with a second consumer —
`ircc-whatsapp-bot` pinned it too, which is why that unpin (ircc grew a
`botOnly` output) was a wave-0 prerequisite rather than part of the absorption
diff.

## License

MIT © Ismail Kattakath
