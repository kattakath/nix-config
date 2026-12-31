# ADR-004: secrets recovery via GCP Secret Manager, Google-canonical identity, and two deferrals

**Status:** **Decided and IMPLEMENTED — all three phases shipped** 2026-09-20 (Phase 1 docs and
markers; Phase 2 the `keychain-secrets` extension; Phase 3 the `cloud-cli` capsule, the
`googleAccount` binding, the inventory moves, the template, and the Access-policy DRAFT). §9 is
the execution record. `backend.type` is `"gcp"` on `macos` since 2026-10-17, once the Secret
Manager API was declared in `infra/gcp/foundation.nix` (§9.3). One thing is deliberately still the
operator's: importing the live Access policy into `cf-tunnel` state — the "ADOPTION IS
IMPORT-FIRST" block in `infra/cloudflare/raspberry-tunnel.nix` (history in §9.10).

**Read §9 before trusting §§1-8.** It records what Phase 2's execution found the design (and
the brief it came from) got wrong. Where §9 and an earlier section disagree, §9 is what the
tree does.

**Deciders:** Ismail Kattakath.

**How this was produced:** a read of README, ADR-001/002/003, `modules/parts/{identity,hosts,
compose}.nix`, the whole `keychain-secrets` capsule, `pgvector-local.nix`, every ast-grep rule,
the template and `bootstrap.sh`, in that order; a baseline `nix flake check` / `nix flake show`
(29 check rows, 82 green rows, 0 failures); a read-only probe of the live Cloudflare Access
policy and IdP objects, and of the operator's `gcloud` session; and a grep inventory of every
committed identifier. Nothing in §7 or §8 is recalled — each line names the file and line it
came from.

---

## 1. Context

Three facts, each already true in this tree, set the problem:

1. **Secrets have no durable source of truth.** The login Keychain is authoritative for every
   personal token (`local.keychainSecrets`; 2026-12-31: renamed `programs.secrets`, with a rename
   shim in `modules/home/secrets-shim.nix`, lego-flakes Phase 1 T9), and it is the ONLY copy. A wiped Mac loses every
   value; `bootstrap.sh` says so and calls the loss acceptable because vendors re-issue. That was
   the right call for a keypair. It is a poor one for ~20 API tokens whose re-issue is twenty
   dashboard visits.
2. **Identity is already Google-shaped, undeclared.** GitHub signs in through Google, FlakeHub /
   Determinate authenticate with the Google identity, and Cloudflare Access's only IdP is the
   Workspace domain (measured 2026-09-20: IdP `Kattakath Google Workspace`, type `google-apps`,
   `apps_domain = kattakath.com`). Yet `modules/parts/identity.nix` has no Google binding at all
   — it is GitHub-centric (`userName`, a noreply `userEmail`).
3. **Engine and personal config are one repo, deliberately** (§4), and the seam between them is
   visible only where a comment happens to say so.

## 2. Decision

1. **GCP Secret Manager becomes the durable source of truth for the operator's personal
   secrets; the login Keychain becomes a fast local cache.** Nothing about how a secret reaches a
   process at runtime changes — the loader, `secret exec`, Touch ID prompts, the index grammar all
   stay byte-identical. What is added is the *write/rehydrate side*, inside the existing
   `keychain-secrets` capsule, as operator-invoked commands only.
2. **GCP, not AWS, because identity is universal on Google.** Every human in this fleet has a
   Workspace account by definition; AWS is a privileged, per-product exception granted to
   specific people (§3 of `identity-and-offboarding.md`). A recovery path gated on the exception
   would leave the baseline human without one.
3. **The Secret Manager resource name is the *reference*** that maps cache ↔ source. It lives
   alongside the cached value on the Mac, never in this public repo (see §8.2 for the tension
   this creates with the brief's proposed option surface).
4. **`mode = "reference"` exists for anything that touches agent logs:** only the resource name
   is exported; the consuming tool resolves it at call time. A resource name without an SSO
   identity to dereference it is a pointer to nothing.
5. **Activation never touches any of it.** `darwin-rebuild switch` does not call `gcloud`, does
   not contact Secret Manager, does not write the Keychain. Asserted by comment now and, in
   Phase 2, by an ast-grep rule in the style of `capsule-must-not-reach-out.yml`.
6. **The Google Workspace account is declared canonical** — a `googleAccount` binding lands in
   `identity.nix` in Phase 3, with the single-lever offboarding property written down in
   `docs/identity-and-offboarding.md` (shipped in Phase 1).
7. **The engine/operator seam is made visible, not enforced:** a grep-able
   `# OPERATOR-ONLY …` marker on every operator-specific block (Phase 1;
   `git grep -n '# OPERATOR-ONLY'` lists them).

## 3. Consequences

- **Three secret models coexist, and the doc says so** (`docs/secrets-and-keychain.md` § Three
  models): agenix for host-bound NixOS/macOS material; firmware-partition planting for the Pi's
  first boot; Secret Manager → Keychain for the operator workstation. None replaces another.
- **A fresh Mac gives nothing up:** bootstrap → `gcloud auth login` (SSO) → `secrets-rehydrate`
  → Keychain repopulated → biometrics as before.
- **The conceal hooks (`secret copy`, `pb-conceal`, the guard's "use the verb that fits")
  become a second layer.** The primary defence for anything log-adjacent is `mode = "reference"`.
- **A new command surface, four verbs, each `--help`-bearing and idempotent:**
  `secrets-rehydrate`, `secrets-push <service> <account>`, `secrets-status`,
  `secrets-resolve <ref>`. Phase 2.
- **Baseline behaviour is proved, not asserted:** the Phase 2 gate is a check that, with
  `backend` unset, `hosts/macos.nix` evaluates to byte-identical `home.activation` output.

## 4. Deferred — stated with the trigger that un-defers each

### 4.1 Namespace rename (`local.*` → an org-branded prefix)

`local.*` stays. 22 option declarations, every doc, every ast-grep rule and two host files use
it, and it collides with nothing today. **Trigger:** these modules are consumed by a *second*
flake alongside third-party modules that could also claim `local.*`. Until then a rename is
pure churn — one `mkRenamedOptionModule` per option, one release of overlap, zero benefit.

### 4.2 Repo split (engine vs. personal)

Stays fused. The split was tried (`[redacted]`, retired 2026-09-15): with one author on both
sides every engine change needed a pin bump in the personal repo or things silently vanished
between activations. A pin is a feature when the two sides move at different speeds and a tax
when they move together. **Trigger:** a second human. **The escape hatch, when it fires:** the
personal flake points its `nix-config` input at a **local working copy** during development —
`path:../nix-config`, or `--override-input nix-config path:$PWD/../nix-config` — and pins to a
rev only at release. Both benefits, neither tax. Not implemented; the OPERATOR-ONLY markers
are the grep that makes the eventual split mechanical.

## 5. Rejected — and why, so it is not re-litigated

| Option | Verdict | Why |
|---|---|---|
| **iCloud Keychain sync as the backup** | Rejected | It is a *sync* system, not a backup: not granular, a restore overwrites everything, and Apple Passwords has no shell client. A recovery path with no CLI cannot be part of `bootstrap → rehydrate`. |
| **AWS Secrets Manager / SSM as the backend** | Rejected | AWS access is the privileged exception, granted per product to specific people. The baseline human has a Google account and nothing else — see §2.2. |
| **sops-nix** | Rejected (reaffirmed) | agenix replaced it 2026-07-08 for the simpler age/SSH model; nothing here changes that trade. agenix keeps the host-bound side untouched. |
| **A per-capsule Postgres** | Rejected (reaffirmed) | `local.rag.pgvector` is the fleet's one loopback Postgres; any capsule needing Postgres sets that flag. Two consumers already ride it (the RAG, the `macos-throwaway` CI job). Dedup by construction. |
| **A parallel `secrets-backend` capsule** | Rejected | The read side already lives in `keychain-secrets`; the write/rehydrate side belongs next to it. A second capsule would be two owners of one Keychain index. |

## 6. What this gives up — stated, not buried

1. **A cloud dependency for recovery.** Today recovery needs a Mac and a vendor dashboard.
   After Phase 2 it needs a Google login and a GCP project that still exists. The project is the
   Workspace-tenant one (§8.1) — losing the Workspace loses recovery, which is the single-lever
   property working as designed, but it is worth saying that the lever cuts both ways.
2. **A second place a secret exists.** Secret Manager is encrypted at rest and IAM-gated, but a
   value that existed only in a Keychain now also exists in a Google project. The `push` verb is
   deliberately never bulk and never runs at activation, so this is opt-in per secret.
3. **Resource names on the Mac in plaintext** — in the item comment or a small local manifest.
   Useless without an identity, but visible to any process that can read the Keychain metadata
   or the manifest. `mode = "reference"` does not hide the name; it hides the value.

## 7. Phase 1 inventory — committed identifiers, FOR APPROVAL (no diff was made)

The brief's rule: no real account id, project id, tenant id, gist id or personal email in a
committed file **outside** `modules/parts/identity.nix`. Grepped 2026-09-20 across the whole
tree, `.claude/` included. Each row names what it is and what the proposed move would be; **none
of these has been moved**.

| # | Where | What | Proposed disposition |
|---|---|---|---|
| 1 | `hosts/macos.nix:301-314` | AWS SSO start-URL id `d-…`, two 12-digit account ids, role names, regions — written into `~/.aws/config` by `programs.awscli.settings` | **Move** → local `~/.aws/config` (already the rule ADR-003 §10.3 and `map/modules-home.md` § bedrock-gate *claim* holds — the code contradicts the docs since the 2026-09-15 fold-in). The new `local.cloudCli.aws` capsule ships `config.example` with placeholders. |
| 2 | `hosts/macos.nix` | four personal Gmail addresses (**`local.gmailMcp.accounts`** since 2026-10-01; was `local.mcpGateway.gmail.accounts`). Retired 2026-11-01 — the claude.ai Gmail connector replaced it. | **Ask.** The comment argues they are already public elsewhere in the tree. They are still personal emails outside `identity.nix`. Options: leave (marked OPERATOR-ONLY, done), or move the list to a Keychain item / local file the module reads at launch. |
| 3 | `modules/home/default.nix:997-1010, 1265-1280` | three git-identity emails in `*.inc` files and in `allowedSigners` | **Ask.** Same shape as #2. The work identity is already hand-placed outside the repo — the same treatment would fit the other two. |
| 4 | `modules/parts/identity.nix:40` | JSON Resume gist id | **Leave** — inside `identity.nix`, now marked OPERATOR-ONLY. |
| 5 | `modules/parts/identity.nix:100-101, 115` | Cloudflare account id, two zone ids | **Leave** — identifiers, inside `identity.nix`, marked. |
| 6 | `infra/cloudflare/raspberry-tunnel.nix` (`mcp-public.nix` **deleted 2026-10-02**) | Access IdP UUID, reusable policy UUID | **Leave** — resource ids, not tenant ids; they are how terranix references existing account objects. (§8.4 is about the policy's *content*, not its id.) |
| 7 | `.claude/settings.json:133` | one 32-hex id | **Ask** — looked like a Cloudflare id by shape; not verified. |
| 8 | `packages/next-right-thing/render.sh:12` | one personal email in a code comment (an example payload) | **Trivial** — replace with `someone@example.com` when Phase 3 touches nearby files. |
| 9 | `docs/*.md`, `sites/ismail-landing/index.html`, `CLAUDE.md:80` | emails in prose, a mailto on the operator's own landing page, an ssh target | **Leave** — documentation and published website content, not configuration. |
| 10 | `secrets/secrets.nix:19` | `macos` host SSH public key, operator public key | **Leave** — public keys are public by construction; agenix recipients. |

## 8. Open — conflicts found in Phase 1 that need the operator's call before Phase 2

These are where the brief and the tree disagree. Per the brief's own rule ("stop and ask"),
Phase 2 does not start until each has an answer.

### 8.1 `<<GCP_PROJECT_ID>>`
`gcloud` is signed in as the Workspace account with project **`kattakath-family`** selected
(read 2026-09-20; the token then needed an interactive re-login, so whether Secret Manager is
*enabled* on it is **unverified**). Confirm this is the project, or name another.

### 8.2 `items = [ … ]` does not exist, and adding it reverses a standing rule
The brief says "`items` — existing shape — extend each item". The capsule has **no** `items`
option: secret *names* live only in the Keychain index, and `CLAUDE.md` § Security states "no
secret names live in `.nix` either (the Keychain index is authoritative)". Declaring items in
Nix would put every service name — and, via `ref`, the **GCP project id** — into this public
repo, which the brief's own §4.1 ("never in the public repo") and §8.5 forbid. Two ways out,
both additive:
- **(a)** keep names out of Nix: `backend.project` / `backend.prefix` default to `null` in
  Nix and are set once on the Mac (a Keychain item `__secrets_backend__` or a `0600` manifest);
  refs are derived `${prefix}${service}/${account}` at runtime; `mode` is a per-item token in
  the index grammar (additive: a new `!` marker, say) or the manifest.
- **(b)** accept names in Nix as the brief literally says, and accept that this repo then
  carries service names and a project id.
**Recommendation: (a).** It honours every rule already in force and still delivers the four
verbs.

### 8.3 AWS profiles are back in Nix, contradicting ADR-003 §10.3 — CLOSED by Phase 3
[`externalization-boundary-adr.md`](externalization-boundary-adr.md) § 10.3 is where
`~/.aws/config` "left every repo" is written (ADR-003, not `repo-map.md` — the earlier
attribution here named the wrong document), and `hosts/macos.nix` did then write the file with
real account ids (inventory #1). Phase 3's `local.cloudCli.aws` was the fix and it **shipped**:
as of 2026-09-20 the only `programs.awscli.settings` string left in the tree is the comment in
`hosts/macos.nix` recording its removal, there is no `sso_account_id`/`sso_start_url` anywhere
in `hosts/macos.nix`, and the real `~/.aws/config` is hand-placed by the operator with
`~/.aws/config.example` as the template. Verified by grep 2026-10-02 — **1 of 1** match in all
tracked `.nix`, and that one is the comment.

### 8.4 The Access policy is an email rule, not a domain rule
Measured 2026-09-20 via the API: reusable policy `mcp-allow-operator` (`b3bd8c38-…`) is
`decision = allow`, `include = [ { email = "ismail@kattakath.com" } ]`. The IdP is already the
Workspace domain. Offboarding today therefore needs a policy edit. **Proposed diff, not
applied:** declare the policy in terranix (`tofu import` the existing object) with
`include = [ { email_domain = { domain = domainName; } } ]`, optionally `require`-ing the
Google IdP. Consequence to weigh: *every* Workspace account on the domain would then pass — with
one human that is the same set; with a second it is the intended set.

### 8.5 The placeholders
| Placeholder | Proposed value | Source |
|---|---|---|
| `<<GCP_PROJECT_ID>>` | `kattakath-family` | live `gcloud config` (§8.1) |
| `<<GCP_SECRET_PREFIX>>` | `fleet/` | brief's example; nothing in the tree constrains it |
| `<<WORKSPACE_DOMAIN>>` | `kattakath.com` | `identity.nix:20`, IdP `apps_domain` |
| `<<GOOGLE_OIDC_APP>>` | `Kattakath Google Workspace` (IdP `3227ee11-…`, type `google-apps`) | live API read |
| `googleAccount` | `ismail@kattakath.com` (= `${loginName}@${domainName}`) | gcloud active account; the Access policy's email |

## 9. Correction record — what Phase 2 found

### 9.0 The §8 answers (operator, 2026-09-20)
Names stay OUT of Nix (§8.2 option a). Placeholders confirmed as §8.5 lists them. Inventory
#1 (AWS profiles), #2 (Gmail list) and #3 (git identities) may all move to local content in
Phase 3. The Access-policy email→domain diff is to be DRAFTED in terranix in Phase 3, never
applied by an agent.

### 9.1 `items[].ref` became annotations + a derived id — the brief's option surface did not ship
There is no `items` option and no `ref`/`mode` per item in Nix. A secret's id is
`sanitize(prefix + SERVICE)` and SERVICE / ENV / account / mode ride on the GCP secret as
**annotations**, so the mapping is derivable in both directions with nothing committed. The
local manifest (`refs.tsv`) is a cache plus the one non-derivable thing, an explicit `--ref`
override. Consequence: **`fleet/` cannot be the prefix** — Secret Manager ids allow only
`[A-Za-z0-9_-]` (read from `gcloud secrets create --help`), so the default is `fleet-`.

### 9.2 The CLIs are installed only when a backend is declared — a deviation, measured
The brief implied the four commands exist whenever the capsule is enabled (`secrets-status`
"runs without network when backend is unset"). First cut did that, and the real host's
`home.activation` **moved** — home-manager's fonts derivation hashes over `home.packages`, so
adding four packages changed two activation scripts and the `darwin-system` drv. Gating the
packages on `backend.type != "none"` restored byte-identity on all three (loader,
`home.activation`, drv) and is the stricter reading of *declaring ≠ installing*. With a backend
declared, `secrets-status --offline` is the no-network path.

### 9.3 `--quiet`, or a disabled API is a false success
Measured: with the Secret Manager API **not enabled** on `kattakath-family`, `gcloud secrets
list` **prompted** ("enable and retry? y/N") from inside `secrets-rehydrate`, the loop ran over
nothing, and the command reported `0 written` with exit 0. Every gcloud call now runs
`--quiet`, and listing goes through one `list_remote` that dies with gcloud's own error line.
The same run established the **operator action Phase 2 cannot take**: enable
`secretmanager.googleapis.com` on the project (console link is in the error text). **Done
2026-10-17, declaratively** — an entry in `infra/gcp/foundation.nix`'s `services`, applied with
`gcp-foundation-apply`, not a console click.

### 9.4 No delete-then-add
The brief specified "delete-then-add, since `security` cannot update in place". The capsule's
own writer `set-secret` already uses `add-generic-password -U` (update in place) and is the
index's single writer, so rehydrate pipes values into it and never touches the Keychain
directly. Reuse over a second writer.

### 9.5 A one-line loader diff that the fixture could not see
The fixture check compared two configs that both carried the new module text and passed,
while the REAL host's loader gained one whitespace-only line from an empty `optionalString`
on its own line. Caught only by the pre/post capture of the real host; fixed by attaching the
interpolation to the preceding `fi`. Lesson, same as ADR-002 §9.4: a fixture proves shape, a
capture of the real host proves identity — keep both.

### 9.6 Session probing is not permission probing
`gcloud auth print-access-token` succeeded while `gcloud projects list` had failed minutes
earlier with "reauthentication failed" — the two go through different scopes. `require_session`
is therefore necessary but not sufficient; `list_remote`'s loud failure is what actually gates
a run.

### 9.7 Phase 3 — what moved, what did not, and why
- **AWS profiles (inventory #1): moved.** `programs.awscli.settings` left `hosts/macos.nix`;
  the new `cloud-cli` capsule (`modules/features/cloud-cli/`, born in-tree) installs the CLI +
  `aws-sso-util` and writes `~/.aws/config.example`. The operator's live `~/.aws/config` was a
  store symlink; `adoptAwsConfig` (already in `claude-bedrock-gate.nix`) turns it into a real
  `0600` file on the first activation, so nothing is lost.
- **Git identities (inventory #3): moved, with the same adoption trick.** The per-context identity
  `.inc` files and `allowed_signers` are hand-placed now (and since 2026-10-20 routed by ONE
  hand-placed `local.inc`) (`adoptGitIdentityFiles` in
  `modules/home/default.nix` copies the existing symlinks out before orphan cleanup). `gitlab.inc` stayed in
  Nix, derived from `config.fleet.googleAccount`, until its gitlab.com route was dropped on 2026-10-21.
- **Gmail account list (inventory #2): NOT moved — blocked by ADR-003, reported rather than
  forced.** It was `local.mcpGateway.gmail.accounts`, consumed at EVAL time (one launchd agent per
  address), so it could not be read from a local file without moving gateway-config generation to
  launchd start — ADR-003 §7's MCP overlay, explicitly "not built, and not built first". The four
  addresses stay, marked OPERATOR-ONLY; the `next-right-thing` scripts' default account aliases are
  the same content and stay with them.
  **Re-examined 2026-10-02 and the blocker is GONE — the conclusion is not.** The gateway was
  destroyed and the option is now `local.gmailMcp.accounts` (`modules/home/gmail-mcp.nix`), which
  declares **no launchd agent at all**: it puts one `nix-mcp-gmail-<alias>` launcher per address on
  PATH, and Claude Code spawns them per session. So the eval-time-launchd-agent argument no longer
  applies. What still blocks the move is narrower and worth stating precisely: the **alias is
  derived from the address at eval time** (it names the binary and the per-account credentials
  file), so a runtime-read list would have to generate binaries at runtime too. Same answer, better
  reason — and that is a reason to re-check, not to assume: this item's original rationale was
  obsolete for a day before anyone looked.
  **Retired 2026-11-01 — the claude.ai Gmail connector replaced it.** The option and its addresses left the tree with it.
- **Claude Code user settings: joined the class 2026-09-22, and the class is now named.**
  `~/.claude/settings.json` was a read-only store symlink until
  `modules/home/claude-code-settings.nix` made it a real file that Nix merges its own keys
  into on every activation. It is therefore LOCAL AND UNBACKED, exactly like `~/.aws/config`
  and the `*.inc` files above — the fourth member, not an exception.

  What is at risk is smaller than it looks, and that is why it was accepted rather than solved:
  the merge re-asserts the Nix baseline (the `permissions.deny` floor, `attribution`, the OTel
  `env`) on every activation, so losing the file loses the OPERATOR's preferences only — a model
  picker and a theme, minutes to re-set. The self-healing half was the half that mattered.

  **The trigger, and it names the inventory rather than the example:** when a SECOND piece of
  operator content genuinely needs restoring after machine loss, create ONE private
  operator-content repo for all of them at once — not one repo for the first file that raises
  the question. A private repo for a single preferences file would re-open the private layer
  retired 2026-09-15 and be bigger than its problem.

  **Superseded 2026-11-01:** no private repo is created — operator content lives in Google
  Workspace; see [`agent-resource-externalization.md`](agent-resource-externalization.md) § Client
  config without a private repo.

  **`nix-config` is not a candidate at any size**, and the reason is not what the file contains.
  Its `env` today is `CLAUDE_CODE_ENABLE_TELEMETRY` plus four `OTEL_*` vars — no secrets, no
  account material, measured by reading the live file's keys. The disqualifier is that the UI
  WRITES INTO IT FREELY: a key pasted into the app tomorrow would be published by the next
  commit. Today's cleanliness is a property of today, not a guarantee.

### 9.8 `googleAccount` is a fleet constant, not an identity arg
Adding it to `identityArgs` would have re-created the 2026-09-16 `publicMcpPort` breakage for
every template consumer (a fifth required field in a documented four-field identity). It rides
`config.fleet` and `mkHomeManagerModule`'s fleet-constants list instead, and `flake.identity`
exposes it for `bootstrap.sh`-style reads.

### 9.9 Found in passing — the template had never evaluated for a consumer
`nix flake init -t` + fill placeholders + eval FAILED on `main` too, twice over: the template's
`local.macosGithubRunner.enable = lib.mkForce false` named an option that does not exist for
`hostname = "generic-darwin"`, and `hosts/generic-darwin.nix` declared no
`users.users.<login>` at all, so `home.homeDirectory` was null. `checks.template-consumer` was
green throughout because it added the user by hand and never used the template's own host
file. Fixed: the dead kill-switch is gone, the generic host declares the account (the
`/Users/<name>` literal the ast-grep rule exempts by shape), and the check no longer masks it.
Gate result after the fix: the template evaluates as shipped AND with both new knobs on
(`cloud-cli` file present, four `secrets-*` CLIs and the loader's backend export present).

### 9.10 The Access policy: declared as a domain rule, deliberately un-applied

> **OUTCOME, 2026-10-02 — the shared policy SURVIVED the stack that declared it, and that is the
> best possible vindication of §9.11's two blockers.** When the whole `mcp-public` subsystem was
> destroyed (65 objects, 27 registrations → 0, portal → 0), Cloudflare **refused** to delete
> `mcp_allow_operator`:
>
> ```
> 409  code 12132  "policy is being used by at least one app"
> ```
>
> The app still using it is **the Pi's SSH Access application** — exactly the
> cross-stack coupling §9.11's reviewer flagged as *"cross-stack blast radius"* and as the reason a
> `-/+ replace` must never be allowed ("a replace deletes the object `raspberry_ssh` references (sole
> remote path to the Pi)"). **The API's reference count did what the plan gate was there to do.**
>
> Read the refusal as a **protection, not as leftover debt.** A destroy that had succeeded here
> would have reproduced the 2026-08-20 outage — when this class of object vanished and took `ssh`
> plus both deploy legs with it — deliberately. The object stays. **Do not "finish the cleanup."**
>
> Two things to carry forward: `infra/cloudflare/mcp-public.nix` is **deleted**, so the policy is
> no longer declared in any terranix stack and `raspberry-tunnel.nix`'s literal id is the only
> reference left — if domain-gating is still wanted, it is now that stack's to declare. And the
> general lesson: **a stack is a blast radius only for resources it declares, never for objects it
> shares.**

`infra/cloudflare/mcp-public.nix` declared `cloudflare_zero_trust_access_policy.
mcp_allow_operator` with `include = [ { email_domain.domain = domainName; } ]` and every
portal application references it by resource instead of by literal id. Rendered and
inspected: one policy, `decision = allow`, one `email_domain` rule. It has NOT been applied
and must not be by an agent: the operator `tofu import`s the live object (id in the file
header) and applies after a plan that shows exactly one change. `raspberry-tunnel.nix` keeps the
literal id — a different tofu stack — and the rule change reaches `raspberry_ssh` through the
shared object. The `terranix-infra-reviewer` review is recorded in §9.11.

### 9.11 Reviewer's findings on the policy draft — both blockers proved load-bearing (see §9.10)
Run as this repo's `terranix-infra-reviewer` (review/plan only; it rendered the module,
`tofu validate`d the render against the locally cached provider 5.25.0 in a scratch copy, and
read only state ADDRESSES). Verdict: **safe to land as a draft** — renders, validates,
`include[].email_domain.domain` exists in the pinned schema, every `portal*` app references
the resource, `origin_gateway` untouched. Findings that shape the operator's apply:

| Sev | Finding |
|---|---|
| blocker | The `mcp-public-apply` wrapper's guards compare state−render and empty-state; a **skipped import** shows up as neither. An apply without `tofu import` creates a SECOND policy and leaves `raspberry_ssh` on the old one — "one lever" silently becomes two. Gate: plan must read `0 add / 1 change / 0 destroy`. |
| blocker | The plan must show `~ update in-place`, never `-/+ replace`: a replace deletes the object `raspberry_ssh` references (sole remote path to the Pi). |
| warning | Cross-stack blast radius: the moment it applies, `raspberry_ssh` is domain-gated too — intended (§8.4), and both stacks pin `allowed_idps` to the Workspace IdP, so "any @domain" is "any Workspace account", nothing else. |
| warning | `session_duration "24h" -> null` may appear as API-default noise; anything else on this resource, or any change on another, is drift. |
| fixed | The header named a `mcp-public-plan` app that does not exist → replaced with the hand `tofu plan` in the state dir. `raspberry-tunnel.nix`'s "not declared anywhere" comment → reworded. |
| deferred | `mcp-public.nix` declares no `required_providers` (the sibling does); adding it changes the locked provider alias and needs `state replace-provider` — a separate change, not this one. |

Import address (5.25.0 docs): `tofu import cloudflare_zero_trust_access_policy.mcp_allow_operator '<accountId>/b3bd8c38-e231-4203-ba6b-69fe16e498b3'`. Rollback after apply: restore the email rule via dashboard/API and `tofu state rm` the resource — never by putting the mailbox back in Nix (§9.0).

## 10. Credentials: TOTP seeds and the hardening round (2026-12-08)

**Decision: PARTIAL consolidation.** Grow the `keychain-secrets` capsule with policy,
contract and CLI hardening. Add **no** new repo, daemon, MCP server, merged binary or
second store. The store, the capsule, the index and `pb-conceal` were already one system;
consolidating them further would be "bigger than the problem" (nix-config `CLAUDE.md`
§ Motto). Basis: a nine-agent study (two designs, adversarial security and canon review,
synthesis). The minimal design (P2) won, with four grafts.

### 10.1 What landed

| Phase | Commit | What |
|---|---|---|
| totp | `c98302ef` … `ecccdf4a` | `totp` CLI over `secret`; `_XX` account encoding; `service-pattern.nix` single-sourced |
| P0 | `43126c6a` | values off argv (`kc_put`, `security -i`); `$TOTP_NOW` only in a `testClock` build; `totp add --mirror` opt-in; `tests/real-keychain.sh` |
| P1 | `a1455785` | `env-pattern` / `reserved-prefixes` / `clipboard` / `cli-contract` via one `bindings.nix`; `contract.json` in the `secret` store path; the reserved-prefix fence |
| P2 | `439e4e63` | `security … -g` deny twins in both tiers; ask on `pbpaste`, `osascript …clipboard…`, `ps -E` |
| P3 | kattakath/skills, totp plugin 1.1.0 | the guard reads `contract.json` and fails closed |
| P4 | this pin bump | `credential-guard-parity` (in the capsule; RED on a moved contract value, measured); the red-team table replayed live: 31/31 (23 guard + 1 control, 4 cli, 3 floor; gap/none/residual rows recorded) |

### 10.2 Operator decisions

| Id | Decision |
|---|---|
| D1 | The MCP shell surface is a **declared** credential bypass (residual table in `secrets-and-keychain.md`) |
| D2 | Durable copy of TOTP seeds: **Keychain-only**. Not pushed to Secret Manager, and `secrets-status` does not flag them |
| D3 | `ps -E` exposure of `secret exec` children: declared residual |
| D4 | Destructive verbs on fenced items: ask rules only, no CLI TTY confirm. Of these, the operator approved no rule in this round |
| D5 | Re-check 1Password for Claude before building any browser fill |
| D6 | Recovery codes: human-only |
| D7 | Legacy password items: re-filed under `pw:` by the operator later (no names in the repo) |
| D8 | Scope: phases 0–5 now; phase-6 measurements and the deferrals below are tracked as Google Tasks |

### 10.3 Rejected, so it is not re-litigated

| Option | Why it lost |
|---|---|
| **1Password (`op`, nix-darwin `_1password`)**, the 2x-weighted off-the-shelf candidate | Its "fills without seeing" path covers the Claude desktop app and browser, not Claude Code Bash. It cannot feed the login-Keychain loader or the agenix/GCP chain, and it is a subscription. Revisit per D5 |
| **Bitwarden / `rbw`, pass / pass-otp, gopass, KeePassXC, secretspec** | Each is a second store beside the login Keychain: two copies of every seed (one source) |
| **MCP credential servers** (Bitwarden MCP, `mcp-totp`, gopass-mcp) | They return values or codes into the transcript; `mcp-totp` also keeps a second Keychain copy |
| **A merged `cred` binary or daemon** | It grows a parser bug's blast radius, and two owners of one index is what §5 already rejects |
| **A standalone credentials flake** | It re-splits the ADR-002 capsules |
| **The full kinds taxonomy now** (`kinds.nix` with verbs, clip times, backends) | It closes no proven gap today; `reserved-prefixes.nix` is its minimal slice |
| **iCloud / Passwords.app as the durable copy of seeds** | §5 already rejects it: no shell client. `--mirror` copies there for the human only |
| **A SecItemAdd helper for argv-free writes** | `security -i` measured clean for printable ASCII; a helper means another binary on each item's ACL and a compiler in the sandbox |
| **`contract.json` at a mutable XDG path** | Agent-writable (`ln -sf`); a permissive file would fail open. The store-path realpath beat it |
| **Rendering the deny floor from data** | "RESTATED, NOT DERIVED" (`claude-managed-settings.nix`): a string-match derivation yields `[ ]` on a reword |

### 10.4 Deferred: each with its trigger (watchers are Google Tasks, not repo files)

| Item | Trigger |
|---|---|
| Full `kinds.nix` | A third reserved prefix needs more than `fenced` / `ambient` |
| Recovery-code storage | D2 revisited and the first code set exists |
| An agent recovery verb | Only with a per-use ask and mark-after-success |
| A shape-only PostToolUse redactor | Phase 6a shows `updatedToolOutput` also rewrites the session transcript |
| Rename the plugin to `credentials` | It guards more than `secret` and `totp` |
| A shared shell parser across the guards | After a look-first search (shell-quote, bash-parser, tree-sitter-bash) |

### 10.5 What D2 gives up, stated

**A lost or wiped Mac loses every TOTP seed.** There is no durable copy by decision. Recovery
is per account: each service's own recovery path (backup codes, a second factor, support),
then `totp add` again. If the Google account's own second factor is one of these seeds,
`gcloud auth login`, and with it `secrets-rehydrate`, can become circular; keep that
account's recovery codes off this Mac. Passwords.app, populated by `--mirror`, is a
convenience copy for the human, not a backup (§5).

## Measured (filled in at each gate)

| Metric | Baseline (2026-09-20) | After Phase 1 | After Phase 2 | After Phase 3 |
|---|---|---|---|---|
| `flake.nix` lines | 415 | 415 | 415 | 415 |
| `nix flake check` rows (`checks.*`) | 29 | 29 | 30 | 32 |
| green rows in `nix flake check` | 82 | 82 | 87 | 89 |
| capsules | 6 | 6 | 6 | 7 |
| `local.*` option roots | 22 | 22 | 22 | 23 (`local.cloudCli`) |
| `OPERATOR-ONLY` marker lines | 3 (prose variants) | 31 (28 added) | 31 | 27 (four blocks left Nix) |
| ast-grep rules | 5 | 5 | 6 | 6 |
| `macos` `darwin-system` drv | baseline | identical | identical (`backend.type = "none"`) | MOVED — awscli via the capsule, three git files left `home.file` (declared, expected) |
| committed real ids outside `identity.nix` | 2 AWS account ids, 1 start-URL id, 7 mailboxes | same | same | 0 ids; 4 mailboxes (Gmail list, §9.7) |
