# ADR-005 — Everything declarative: Cloudflare under terranix, GCP alongside it

**Status:** **DECIDED and FULLY IMPLEMENTED 2026-09-22 — phases 0 through 4.** Four decisions
taken in §3. §6 records what each phase actually delivered, §8 what executing them invalidated,
and §8a/§8b the traps each one cost.

> **STACK COUNT: not kept here.** The live stack set is [`map/infra.md`](map/infra.md)'s opening
> table; the stacks added after this ADR are [ADR-012](declarative-gaps-adr.md) § 5. Every count
> below is as of its date. `mcp-public` was **destroyed and deleted** when the MCP
> gateway and its portal were purged — 65 Cloudflare objects across two destroy runs, 0
> registrations (was 27), 0 portals, 0 tunnel, `https://mcp.kattakath.com/mcp` → **403**. Its
> module, its five `mcp-public-*` apps, its `packages.mcp-worker-probe` helper, its GCS state
> object and its `fleet.publicMcpServers`/`publicMcpPort` inputs are gone; every remaining stack
> but `gcp-foundation` (local by design) is on the shared GCS backend. Teardown record:
> [`mcp-public-exposure-design.md`](mcp-public-exposure-design.md) §12; the decisions below are
> unaffected — only the inventory moved. §8c carries this as its newest instance.

**The ask, verbatim:** *"make sure the Cloudflare config is clean, lean and up to date, and
henceforth we maintain it via IaC … so that we have everything declarative and consistent. Need
to do the same exercise with Google Cloud/Workspace."*

**Verdict:** achievable for Cloudflare, and **smaller than it looks** once the account is
measured rather than estimated (§2). Not symmetric for Google: the Workspace provider is dead
upstream (§5), so "the same exercise" cannot mean the same mechanism.

---

## 1. Why this is an ADR and not a task

Three constraints turn a housekeeping job into a decision with consequences:

1. **This repo is public.** Committing a zone publishes its mail routing, DKIM selectors,
   verification tokens and every subdomain — for domains that are not all the operator's.
2. **Terraform state has been lost twice**, both times to a wrong working directory. Adding a
   third stack multiplies an already-realised hazard.
3. **A dead dependency in the identity root** is not the same risk as a dead dependency in a
   build tool, and the Workspace provider is dead.

ADR-001..004 set the precedent that changes of this shape get written down before they get
built. This is that record.

---

## 2. The measured gap

Measured 2026-09-22 against the live account (read-only API sweep), **not** estimated:

| | Managed by terranix | Unmanaged |
|---|---|---|
| DNS records (all 7 zones) | 5 | **93** |
| DNS records (`kattakath.com` only) | 4 | **~21** |
| Zone settings | 8 (`kattakath.com`) | 6 zones |
| Redirect rulesets (ours) | 1 | 6 |
| Access apps / policies / tokens | **all 32** | 0 |
| Tunnels + MCP portal + registrations | **all 47** | 0 |
| Workers | 0 | 1 (`mta-sts`, deleted 2026-11-07) |

(That 47-object row is the measured gap as of 2026-09-22. For contrast, the 2026-10-02 teardown
destroyed **65** objects across the MCP half alone — the subsystem roughly doubled in object count
between being brought under IaC and being removed, which is the best available evidence that
declaring it was what made removing it safe at all.)

Two corrections to the first-pass reading, both of which shrink the work:

- **Most rulesets are not ours.** Each zone shows 3-4 rulesets, but three are Cloudflare's own
  (`Cloudflare Normalization Ruleset`, `Cloudflare Managed Free Ruleset`, `DDoS L7 ruleset`).
  Exactly **one** per zone is authored (`redirect-www-to-apex-<zone>`), and `kattakath.com`'s is
  **already managed**. cf-terraforming has a specific fix for people who import the managed ones
  by mistake; do not be one of them.
- **`kattakath.com`'s zone settings are covered by the `cf-tunnel` stack; its redirect ruleset is `cf-zones`'s** (`infra/cloudflare/kattakath-redirects.nix`).

**So the phase-1 job is ~21 DNS records, not 98.** The headline number was true of the account
and false of the decided scope.

### What is already right, and stays untouched

`ssl=strict`, `min_tls_version=1.2`, `always_use_https=on`, HSTS on (6 months, nosniff) —
declared in `infra/cloudflare/raspberry-tunnel.nix`, verified live. Both tunnels healthy (4
connections each). One service token, expiring 2027-09-12. One IdP.

---

## 3. The decisions

| # | Decision | Chosen |
|---|---|---|
| 1 | Where zone data lives | **In-repo, `kattakath.com` only** |
| 2 | State backend | ~~**Cloudflare R2**~~ → **SUPERSEDED: GCS** (§3.2, §8.1) |
| 3 | Google scope | **GCP declarative; Workspace stays a runbook** |
| 4 | Sequencing | **This ADR first, then build** |

### 3.1 In-repo, `kattakath.com` only

The instinct "DNS is sensitive, keep it private" is **half wrong, and the half matters.** DNS is
world-readable by design: anyone can query `kattakath.com` and get every record this repo would
commit. Publishing the operator's own zone discloses approximately nothing that `dig` does not.

What a public commit *does* disclose is **aggregation across domains that are not only the
operator's** — a client's zone, `dontsell.ai`, `aloshy.ai`, `snoringirl.com`, `etuper.com`.
Publishing another business's zone in a personal public repo is someone else's
disclosure to make.

So the line is drawn by **ownership, not by secrecy**: the operator's own zone goes in the
public repo, the rest stay hand-managed until they have a home of their own.

**Accepted cost, stated so it is a choice:** six of seven zones remain non-declarative. The ask
said "everything"; this delivers one zone fully and defers six. That is a narrowing of the
request, taken deliberately, and §7 records the trigger for revisiting it.

**Rejected:** a private data file (ADR-004 phase 3's pattern) — correct for *secrets*, overkill
for records already answerable by a public DNS query, and it would hide the operator's own zone
for no gain. **Rejected:** a private data repo — re-introduces exactly the private layer retired
2026-09-15.

### 3.2 ~~Cloudflare R2 for state~~ — SUPERSEDED 2026-09-22: the backend is GCS

**What shipped:** R2 was never enabled on the account, the operator opened GCP billing instead,
and phase 1 migrated every remote-state stack to the versioned, encrypted GCS bucket
`kattakath-tofu-state` (§6 phase 1, §8.1). Five of six stacks composed it then (today's set:
[`map/infra.md`](map/infra.md)); `gcp-foundation` keeps **local** state because it
declares that bucket, and is encrypted by the same prelude (§4).

**The rest of this section is kept as history, not as a plan** — the problem statement below is
still the reason a shared remote backend exists at all, and the CRC32 footgun is worth knowing
if R2 ever returns.

Before phase 1 there was **no backend block**, by deliberate design: each app pins its own working
directory (`$XDG_STATE_HOME/nix-config-*`, 0700, umask 077, state 0600) because state was lost
twice to `tofu` running in whatever the CWD happened to be.

That fixed the CWD hazard and left a second one standing, which the 2026-09-22 review named:
**tofu state is per-USER.** A second admin account on this Mac has no such directory, so `tofu`
from their session sees a pristine workspace and plans to **create** a tunnel, DNS records and
Access objects that already exist. The `MCP_PUBLIC_ALLOW_CREATE` guard existed precisely because
neither the drop-delta nor the empty-render check can see that case. **That guard went with the
`mcp-public` stack on 2026-10-02 and the hazard it named did NOT go with it** — the per-user
working-directory trap applies to every remaining stack, and the shared remote backend (not the
guard) is what removes the class.

A shared remote backend removes the class rather than guarding it — **that half held**, and GCS
delivers it. The R2 argument that did not: the account already exists, the free tier covers a few
hundred KB of state, and it does not couple Cloudflare's own IaC to a second cloud's
availability. The first premise was false (R2 was never enabled) and the operator's new billing
account made the third premise cheap to pay.

**The R2 footgun, kept because it would bite again:** R2 does not implement CRC32 checksums, so the
AWS SDK's default returns `Header 'x-amz-checksum-algorithm' with value 'CRC32' not
implemented`. The backend block needs `skip_s3_checksum = true` plus
`skip_credentials_validation`, `skip_metadata_api_check`, `skip_requesting_account_id`,
`skip_region_validation`, `region = "auto"`, and an explicit `endpoints.s3`.

**State encryption is not optional here.** Both existing states hold a tunnel connector token in
plaintext and the MCP one also holds an Access service-token secret. Moving that to object
storage without OpenTofu's state encryption would take a secret that is currently 0600 on one
disk and put it in a bucket. Phase 1 configures encryption in the same change as the backend, or
phase 1 does not ship.

### 3.3 GCP declarative, Workspace as a runbook

See §5. The provider is archived; the identity root is the wrong place for a single-maintainer
fork.

**Narrow reopening (2026-11-03): Gmail filters and labels only**, via gmailctl. It is a
maintained tool that never touches the identity root. The directory, Drive and sharing stay a
runbook. See [ADR-012](declarative-gaps-adr.md) § 3 "Gmail and ADR-005 § 3.3".

**Narrow reopening (2026-11-15): Chrome browser policy on one organizational unit only.** The
operator's decision, made to replace the Home Manager External Extensions lane, which needed
manual steps per profile. Three things bound it:

- **Scope.** Chrome policy on the unit that holds enrolled BROWSERS. No account, group, licence
  or directory setting. The identity root in §5 stays a runbook.
- **Credential.** A key-less service account holding a Chrome-only admin role, restricted to
  that one unit. If the role can reach the root unit, the work stops there.
- **Provider.** `macadmins/googleworkspace`, a different fork from the one §5 names. Measured
  2026-11-15: created 2026-04-13, signed releases on both registries, 19 commits since
  2026-08-01 from **two committers (18 and 1)**. That meets the §7 trigger only weakly, so
  this reopening rests on the narrow scope, not on the fork's health. Its Chrome resources
  have no CI coverage of read, import or update: they are tested on a child unit first, and
  a `destroy` is never run (it resets the unit to inherit, which removes a force-install).

The directory, Drive, sharing and domain-wide delegation stay a runbook.

---

## 4. Target shape

Three Cloudflare stacks at decision time, plus the two GCP stacks §5 decided (today's set:
[`map/infra.md`](map/infra.md); later additions: [ADR-012](declarative-gaps-adr.md) § 5). Every
stack but `gcp-foundation` composes one shared backend; `gcp-foundation` keeps **local** state because it declares the bucket the others
live in (its local state is still encrypted — it sources the same prelude). One rule for what
belongs where:

> **A stack is a blast radius, not a category.**

| Stack | Owns | Why separate |
|---|---|---|
| `cf-tunnel` | raspberry's tunnel, ingress, hosted-site DNS + zone settings | Breaking it takes the Pi offline |
| ~~`mcp-public`~~ | ~~the published MCP gateway, portal, Access, service token~~ | **DELETED 2026-10-02** — destroyed, not merely unmanaged. Do not re-add a stack to publish MCP |
| `cf-zones` **(new)** | `kattakath.com` DNS records not owned above (the `mta-sts` Worker it once planned to own was deleted 2026-11-07) | Breaking it takes **mail** down |
| `cf-access-org` **(added 2026-09-22)** | the Zero Trust organisation: `auth_domain` + the login page's branding | Breaking it locks **every** Access application at once |

Mail is the argument for the third stack. `MX`, DKIM and DMARC records are the highest
consequence-per-byte objects in the account and they share no failure mode with a tunnel. They
should not ride in a plan whose other half is a Pi.

**`cf-access-org` is the rule applied to its own limit case: one resource, its own blast
radius.** `cloudflare_zero_trust_organization` owns `auth_domain`, the sign-in host for every
Access application in the account — so it sits *above* the other Cloudflare stacks rather
than beside them, and a bad apply takes out the Pi's SSH gate along with anything else gated there.
(At decision time the "anything else" was the MCP portal; since 2026-10-02 the Pi's SSH app is the
**only** thing behind this `auth_domain`, which makes a bad apply *harder to notice*, not less
consequential — there is no second victim.) That
it contains a single resource is not an argument for folding it into a neighbour; the rule keys
on consequence, not on line count.

Two things make it sharper than the others, and both are written at the module:

- **Every attribute is optional** in the pinned provider (5.25.0, verified via
  `tofu providers schema -json`). There is no "manage only `login_design`" mode, so a render
  that declares just the branding is not a safe subset — it is a description of an organisation
  whose other fields are unset. The module therefore **mirrors** the live object.
- **Import, never create.** There is one organisation per account and it predates this repo, so
  the damaging shape is an apply against empty state. The wrapper refuses exactly that, and
  refuses a render that has lost `auth_domain`.

*Why it is under IaC at all:* the login page is the only surface in the whole MCP connector flow
that carries the operator's mark. Claude renders a generic globe for every custom connector —
`serverInfo.icons` exists in MCP spec 2025-11-25 but Claude does not read it
([anthropics/claude-ai-mcp#152](https://github.com/anthropics/claude-ai-mcp/issues/152), open
since 2026-04-06), and Cloudflare's portal object carries no icon field to put one in either
(measured 2026-09-22, the object has no logo/icon/branding key). Branding is therefore *only*
available at sign-in, which makes it worth declaring rather than clicking.

### Import mechanism

`cf-terraforming` (0.29.0, in nixpkgs) **for import IDs only** — not for config generation. It
emits HCL; this repo renders JSON from Nix. Generating HCL and hand-translating it would create
exactly the drift this repo exists to prevent.

DNS records are **data**: a Nix list per zone, rendered by one `map`, the same shape
`hostedSites` already uses (`publicMcpServers` was the other example of it until the MCP stack was
deleted 2026-10-02). The generator stays in Nix; cf-terraforming
supplies the `<zone-id>/<record-id>` pairs that `tofu import` needs.

---

## 5. Google: the asymmetry, and the finding that causes it

**`hashicorp/terraform-provider-googleworkspace` was archived 2025-06-30.** No releases, no
issue triage, no maintenance. A community continuation exists
(`TrogonStack/terraform-provider-googleworkspace`, which also reaches the Drive API).

This matters more here than it would elsewhere. `docs/identity-and-offboarding.md` establishes
the Workspace account as the **single lever**: suspend it and every derived login goes with it.
GitHub, FlakeHub, Cloudflare Access and GCP all trace to it. Putting an unmaintained provider in
the path of that lever means a Google API change could leave the one account that controls
everything unmanageable by the tool that claims to manage it — and the failure would surface at
the worst possible moment, during an offboarding.

| | GCP | Workspace |
|---|---|---|
| Provider | `hashicorp/google`, first-party, active | **archived 2025-06-30** |
| Decision | **Declarative under terranix** | **Runbook, reviewed, not automated** |

**What GCP covers today** (`infra/gcp/foundation.nix`, phase 3): enabled APIs, service accounts,
IAM bindings, and the state bucket — 3.2 *was* revisited, and the bucket is declared here rather
than at Cloudflare. Secret Manager's **API** is declared there too (2026-10-17, for ADR-004's
durable store); the secrets themselves are written by `secrets-push`, never by Terraform — a
declared secret would put its value in state.

**Blocked:** the survey could not run — `gcloud` returned `Reauthentication failed. cannot prompt
during non-interactive execution`. Active accounts are `ismail@kattakath.com` (project
`kattakath-family`) and a client-tenant account. An operator `gcloud auth login` gates phase 3.

---

## 6. Phased plan

| Phase | Deliverable | Gate |
|---|---|---|
| **0** | ~~Cleanup~~ — **DONE.** Orphan policy deleted (3 remain, all referenced). `telegram` re-registered twice; it still reads `error` — see below | Import a clean account, not cruft |
| **1** | ~~R2 bucket~~ — **DONE on GCS instead.** The operator opened a billing account, which made GCS available; it also has the native state locking §8.1 flagged as unverified for R2. Bucket `kattakath-tofu-state` (versioned, uniform access, public access prevented, 10 non-current versions), every remote-state stack migrated (five then), `gcp-foundation` excepted by design (§4) — state **encrypted** with a Keychain passphrase via `TF_ENCRYPTION` | met: every remote-state stack re-plans clean from the backend |
| **2** | ~~`cf-zones` stack~~ — **DONE.** 22 records imported; `cf-zones-plan` reads *"No changes. Your infrastructure matches the configuration."* | met |
| **3** | ~~GCP survey~~ — **DONE.** `infra/gcp/foundation.nix` (APIs, automation identity, state bucket) and `infra/gcp/budget.nix` (a 5 CAD spend ALERT). Everything created by hand during the session is imported, so both re-plan clean | met |
| **4** | ~~`docs/workspace-runbook.md`~~ — **DONE.** It found `ws-domain-admin`, an account no file in this repo mentioned, carrying a long-lived key. The first write-up called that a live hole in the single lever; the Admin console then showed the delegation table **empty**, so it was latent, not live — §8b. The key was deleted anyway, and the account's own description now states what is true | met: reviewed against `identity-and-offboarding.md`, which is consistent with it |

**The gate is the same every time, and it is the only one that matters:** an import is correct
when the plan is **empty**. A non-empty plan after import means the Nix does not describe what is
live, and applying it would change production to match a guess.

---

## 7. What would reopen a decision

| Trigger | Revisit |
|---|---|
| A second business zone needs declarative management | 3.1 — the private-repo option becomes cheaper than six hand-managed zones |
| A second human gets an account on this Mac | 3.2 is already urgent rather than prudent; do phase 1 first |
| The Workspace fork gains a second maintainer or Google ships a first-party provider | 3.3 |
| ~~R2 state locking proves unavailable (§8)~~ **— FIRED, and R2 never got that far** | 3.2 is settled: the backend is GCS, which has native locking |

---

## 8. What execution invalidated

Written as "verify before phase 1". Phase 1 then went somewhere else, so items 1 and 2 were
never reached — kept, struck through, because *why* they stopped mattering is the useful part.

1. ~~**State locking on R2.**~~ **MOOT — the backend is GCS.** R2 was never enabled on the
   account (`Please enable R2 through the Cloudflare Dashboard`), the operator opened GCP
   billing instead, and GCS has native locking. The concern that made this item worth writing
   was real; the product it was about is not in the fleet.
2. ~~**State encryption + R2 together.**~~ **MOOT for R2, DONE for GCS.** Encryption shipped in
   the same change as the backend, as §3.2 required. Verified by reading an object back: pbkdf2
   metadata, zero occurrences of any resource type in the payload.
3. ~~**`ismail.kattakath.com` appears in `cf-tunnel` state**~~ — **RESOLVED 2026-09-22, and it
   was real.** `cf-tunnel` state OWNED the record while its render no longer declared it, so the
   next `cf-tunnel-apply` planned a **destroy** of the record serving the GitHub Pages site. The
   drop-delta guard would have refused rather than deleted — the hazard was a permanently blocked
   apply, not data loss. Fixed by `tofu state rm` (untracks, does not delete) and re-import into
   `cf-zones`, which now owns it. The same apply also cleared a second piece of drift: the tunnel
   ingress still routed `ismail.kattakath.com` to the Pi.
4. **cf-terraforming against provider v5.** The provider is 5.25.0 (2026-09-11); confirm the
   generated import IDs match the resource types this repo actually declares.

---

## 8a. Findings from executing phases 0 and 2

| Finding | Detail |
|---|---|
| **`telegram` is stuck on Cloudflare's side** | Through the exact edge path with the exact service token it returns its **5 tools in under a second**, and a *freshly created* registration still reads `error` immediately. Not the server, not the tunnel, not the token — the portal is beta. One server of 26; left as-is rather than chased. |
| **The module system cost an infinite recursion for nothing** | Routing the records through `config.fleet.dnsRecords` recursed: `config` inside a terranix `_module.args` block resolves to *that* module's config. The error names `dnsRecords` rather than the cause. Data with ONE consumer is now a plain list (`infra/cloudflare/kattakath-dns.nix`). |
| **A top-level `assert` in a terranix module is the same trap** | `assert …; { … }` forces a module argument while the module is still being constructed. Both assertions now live inside the rendered value, where they fire at render time. |
| **The record count was 22, not the ~21 estimated** | §2's estimate was one low. |

## 8b. Findings from executing phases 1 and 3

| Finding | Detail |
|---|---|
| **The google provider ignores `CLOUDSDK_CONFIG`** | Its Go auth library reads the well-known ADC path, so `gcloud` was scoped to this repo while `tofu` silently used the GLOBAL credential. It surfaced as a 403 on `iam.serviceAccounts.getAccessToken` that no IAM grant could fix — because the grant was on the right account and the call was not. The devShell now exports `GOOGLE_APPLICATION_CREDENTIALS` as well. |
| **A quota project BREAKS impersonation** | Setting one makes the client attach `x-goog-user-project` to every call *including the impersonation call*, and that header is itself serviceusage-gated. With impersonation the final call carries the service account's credential and needs no quota project at all. |
| **Budget currency must match the billing account** | The account is CAD; a USD budget is rejected as a bare `400 Request contains an invalid argument` — no field violation, no mention of currency, and gcloud returns the identical error. |
| **The foundation stack runs as the OPERATOR, not the SA** | Running it as the automation account would require granting that account serviceUsageAdmin + iam.serviceAccountAdmin + projectIamAdmin — the power to re-grant itself anything. The privileged bootstrap stays with the human; the narrow stacks use the least-privileged identity it creates. |
| **Migrating unencrypted state needs an explicit `unencrypted` fallback method** | An empty `fallback {}` is an `Invalid expression`. The migration config declares `method "unencrypted" "migrate" {}` and references it; the committed prelude has no fallback and sets `enforced = true`, so a post-migration unencrypted payload is an error rather than a silent downgrade. |

## 8c. The rot this ADR kept demonstrating

`checks.<system>.docs-indexed` refuses a document nothing **links**. Nothing refuses a document
nothing **updates**, and every documentation failure in this work was the second kind — a true
sentence that went stale while the thing it described moved:

| Stale claim | Moved underneath it |
|---|---|
| This §'s own status tail: *"Nothing in this note has been applied"* | 20 words after a header reading FULLY IMPLEMENTED |
| `CLAUDE.md`'s pointer here: *"NOT implemented"*, *"R2 backend"* | phases 0-4 shipped; the backend became GCS |
| §6 phase 4: the delegation key *"SURVIVES suspending"* | corrected to latent hours later, then the key was deleted |
| §8.1-2: *"verify before phase 1"* | phase 1 went to GCS, so neither was ever reached |
| `identity-and-offboarding.md`: the `email_domain` caveat | the policy was applied the same day |
| §4's *"four today"* and §6 phase 1's *"all four stacks migrated"* | a fifth and sixth stack landed; five share the backend and `gcp-foundation` keeps local state. **This ADR was the LAST file still saying four** — every other source had been corrected to six/five |
| §3's decision table + §3.2's heading: *"Cloudflare R2"*, plus §5's *"if 3.2 is ever revisited"* and §7's R2-locking trigger | §8.1 **in this same file** already read MOOT. The shortest pair yet — a decision and its own supersession record, one scroll apart, because a struck-through §8 is not where anyone looks up what the backend is |
| §4 + §6 phase 1 + §7's trigger table + this §'s own *"corrected to six/five"* row: **six stacks, five on the backend** | `mcp-public` was destroyed and deleted 2026-10-02; it is **five and four**. The count has now been wrong in this file in BOTH directions — too low while stacks were being added, too high once one was removed — which is the argument for the count living in exactly one place and every other mention pointing at it |

**The shape:** a status written once, restated somewhere else, then updated in one place. Every
instance here was a pair — a bold header and its own tail, a document and its index entry, a
finding and the correction that followed it.

**And the 2026-10-02 instance adds a direction nobody designed for: DELETION.** Every row above is
a claim that went stale because something was *added* or *changed*. A stack being **removed**
invalidates a different class of sentence — not just counts, but live instructions
(*"always `*-plan` first — every stack has one"*), guard names, state-bucket prefixes and
cross-references — and it does so in files that had no reason to be touched. The rot is wider per
removal than per addition, because an addition leaves old sentences true while a removal makes them
false.

**The last row is this section rotting under its own rule.** The document that names the shape
held a stale count for hours after every other file was fixed, and this table did not list it —
so "known rot site" includes **the register of rot sites**. Add the row when you fix the pair.

**No check is proposed.** "Documentation agrees with reality" is not mechanisable, and inventing
a gate for it would be the bespoke wheel this repo's motto rejects. What is cheap is knowing
where rot collects: **if a status is asserted in two places, that pair is a known rot site.**
Update the pair or assert it once and link.

**Why this lives in an ADR rather than a rules file**, since that was asked and the answer is
easy to lose: a rule keeps its evidence. Lifted somewhere general it arrives with no instances
attached, and a general rule nobody can point at an example of is precisely the thing that goes
stale unread — which would make this section an instance of itself. **Move it only when a second
instance appears OUTSIDE this ADR's orbit**, not because it feels like it deserves promotion.
(One already has: `fleet-doctor` claimed a merge queue serialised PRs for hours after #560
removed it — the exception that shows this generalises, and the first half of that trigger.)

## 9. What this ADR does not do

- It does not move the six other zones. That is 3.1's accepted cost, not an oversight.
- It does not automate Workspace. That is 3.3, and it is a decision, not a gap.
- It does not touch the Access/tunnel/MCP objects — those are **already** fully declarative, and
  the cheapest way to break working IaC is to re-import it.

## 10. What stays out of IaC, by design (census 2026-11-07)

A full live census of both Cloudflare accounts and the `kattakath-family` GCP project, then a
second pass that adopted or deleted everything adoptable: every Access app, the Gateway
location, the device profile, every API (declared set = live set), the operator's own
grants and the `_Default` log bucket. Unused objects (WARP enrollment, Gateway rules, the
App Launcher, email-routing addresses) were deleted. Only these remain, and a census that
finds one is **not** drift.

| Object | Why it cannot be declared here |
|---|---|
| Every zone except `kattakath.com` | §3.1: ownership. Deliberately not listed, for the same reason |
| GCP OAuth clients and the consent screen | No Terraform resource exists |
| Secret Manager `fleet-*` secrets | Their source of truth is the login Keychain; `secrets-push` owns the copy (ADR-004) |
| Workspace domain-wide delegation | §3.3: Admin console only, no maintained provider |

Not a gap: the `_Required` log bucket. Google creates it, locked, in every project, so a
rebuilt project has it with no declaration.
