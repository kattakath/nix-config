# Google Workspace — the runbook, because it cannot be code

**Status:** ADR-005 phase 4. Current as of **2026-09-22**, measured against the live tenant.

Every other surface in this fleet is declarative. This one is not, and that is a **decision**
rather than a gap — ADR-005 §3.3. The reason is one line:

> `hashicorp/terraform-provider-googleworkspace` was **archived 2025-06-30**. No releases, no
> issue triage, no maintenance.

A community fork exists. It is not adopted, because Workspace is the **single offboarding
lever** every other login derives from ([`identity-and-offboarding.md`](identity-and-offboarding.md)),
and an unmaintained provider in that path fails at exactly the moment it is needed.

So Workspace is operated by hand, and this page is what "by hand" is allowed to mean: a written
inventory, a verification command per item, and the two things that must never be done.

---

## 1. What exists, measured

| Object | Value | Where it is configured |
|---|---|---|
| Organisation | `kattakath.com`, id `26567817213` | Workspace / Cloud Console |
| Canonical identity | `config.fleet.googleAccount` | **declared** (`modules/parts/identity.nix`) |
| Cloudflare Access IdP | `Kattakath Google Workspace`, type `google-apps` — the **only** IdP | Cloudflare, declared |
| GCP project | `kattakath-family`, billing account: `gcpBillingAccountId` in `modules/parts/identity.nix` | **declared** (ADR-005 phase 3) |
| Admin-SDK automation identity | `ws-domain-admin@kattakath-family.iam.gserviceaccount.com` | account **declared**; its power is not — see §2, and §8 for its one job |
| Terraform automation identity | `tofu-fleet@kattakath-family.iam.gserviceaccount.com` | **declared**, impersonated, no key |
| Workspace-facing APIs | `admin`, `drive`, `gmail` | **declared** — in `infra/gcp/foundation.nix`'s `services`; §3's `gcloud services list` is the check |
| Gmail for agents | Kattakath Workspace's `gmail_*` tools, the only lane; the claude.ai Gmail connector is denied (`deniedMcpServers` in `modules/home/default.nix`, operator's Google rule 2026-11-28) | the portal and its Gmail app are **declared** (`infra/cloudflare/mcp-portals.nix`, `workspace-mcp-apps.nix`); the claude.ai connector is account state |

Everything marked *declared* re-plans clean. Everything else is in this document because there
is nowhere else to put it.

---

## 2. The part no provider can reach

`ws-domain-admin` is NAMED for domain-wide delegation — the authority to act as any user in the
domain, without that user's consent, for a granted scope list.

**It does not have it. Verified 2026-09-22 in the Admin console: the API clients table under
Security → API controls → Domain-wide delegation is EMPTY.** No client is registered, so no
scope is delegated to anything.

That gap between the name and the reality is the finding. The account's own `description` field
reads "Domain-wide delegation for Admin SDK domain + site verification", which describes an
intent that was never completed — and which reads, to anyone auditing, as authority that exists.

Such a grant — if one were ever made — lives in the **Workspace Admin console** (Security → API
controls → Domain-wide delegation), keyed by the service account's OAuth **client id** and a
scope list. No Terraform provider can read or write it: not the archived Workspace one, and not
`hashicorp/google`, which manages the account but never its delegation. That is why the table
can only be checked by eye, and why this page records what it looked like.

`infra/gcp/foundation.nix` therefore declares **the account only**, and says so at the
resource. That split is the honest one: the identity is code, the authority is a console screen.

### Its key — DELETED 2026-09-22

`ws-domain-admin` carried a **USER_MANAGED** key (created 2026-09-07, id `22ada9c0…`) with its
private material in the login Keychain. It granted nothing: no delegation was registered, and the
account holds no GCP project role. An unused long-lived credential on a domain-admin-shaped
account is the cheapest thing in this fleet to remove and the most expensive to explain later, so
it was removed — both halves:

```
gcloud iam service-accounts keys delete 22ada9c0… --iam-account=ws-domain-admin@…
secret rm gcp:kattakath-family:ws-domain-admin-key
```

Checked first, and this is the check to repeat before deleting any key: no env binding, no
launchd agent, no reference anywhere in this repo outside its own documentation.

**One key remains and must stay: the `SYSTEM_MANAGED` one.** That is Google's own, rotated by
Google, and it is what makes *impersonation* possible. Deleting it is not a hardening step.

**Why this mattered even though nothing was delegated.** The lever in
[`identity-and-offboarding.md`](identity-and-offboarding.md) revokes everything that
authenticates *as the human*. A delegated key would not: it authenticates as itself and then
impersonates whoever it likes. No delegation existed — but a key sitting ready on an account
named for delegation is one console click away from that being true, and the click leaves no
trace in this repo.

**Anecdote:** suspending the account changes the locks on the building. A delegated key is a
master key cut for a contractor — the new locks do not know about it. *(Where it broke down here:
the key was cut but no door had been fitted to it. Destroying it while that was still true cost
nothing.)*

### Drive shares that infra depends on (ADR-011 step 11)

The fleet-history Sheet (Drive, `05 Projects`; its id is the `ROLLUP_SHEET_ID` repository
variable, never written here) is shared with exactly two service accounts from
`infra/gcp/foundation.nix`. They are Drive permissions, so no provider manages them:

| Account | Role | Why |
|---|---|---|
| `grafana-rollup-writer@…` | Editor | the daily `grafana-rollup.yml` job writes one row |
| `grafana-sheets-reader@…` | Viewer | Grafana's Sheets datasource (`fleet-history`) reads it back |

Check with the Drive permissions API. Exactly the owner plus these two must be listed. Removing
the reader's share blinds the Grafana history panels, and removing the writer's share stops
the rollup. Neither failure deletes data.

### Google Cloud session control and the drift check (ADR-012 step 1)

Admin console › Security › Access and data control › Google Cloud session control requires
reauthentication every 16 hours, with **Exempt Trusted apps** ticked. A lapse fails every
GCS-backed plan with `invalid_rapt`, which the daily `nix-terranix-drift` agent would report
each morning. So the ADC OAuth client, **Google Auth Library**, is set to **Trusted** for the
whole domain under Security › API controls › App access control › Configured apps
(2026-11-03). That makes the ADC login exempt; the gcloud CLI's own client stays subject to the
policy. If the drift check reports `reauth` again, check that this entry is still Trusted and
that the exemption box is still ticked.

### Agentic OAuth clients — decided: none marked (2026-11-06)

Google's "agentic" setting (`is_agentic`) gates only Google's hosted **Workspace MCP
servers**: from 2026-11-11 they reject clients not marked agentic, and from 2026-11-12 an
existing client's setting is fixed (Google Workspace email, 2026-10-12, listing this project).

- **Nothing here breaks.** The gmailctl client (§ 7) is a non-agentic Desktop-app client. gmailctl
  is not an agent and calls Workspace **REST** APIs, so REST callers are unaffected.
- **Not flipped on purpose.** Google says traffic that mixes agent and non-agent use needs a
  separate client for the agent. Agentic clients also get agent access controls, which would
  reach gmailctl.
- **To adopt Google's MCP servers later:** create a **new** OAuth client marked agentic for
  the agent only. A new client can be made agentic at any time; only flipping the existing one
  ends on 2026-11-12.

---

## 3. Verify

Run inside `nix develop`, so gcloud and ADC are scoped to this repo.

```bash
# The account exists and is not disabled
gcloud iam service-accounts describe ws-domain-admin@kattakath-family.iam.gserviceaccount.com

# KEYS. Expected: exactly ONE, and SYSTEM_MANAGED. Any USER_MANAGED key here is
# an incident, not drift — the last one was deleted 2026-09-22.
gcloud iam service-accounts keys list \
  --iam-account=ws-domain-admin@kattakath-family.iam.gserviceaccount.com

# The Workspace-facing APIs are the three expected ones
gcloud services list --enabled --project=kattakath-family | grep -E 'admin|drive|gmail'

# Cloudflare still trusts exactly one IdP
#   (needs CLOUDFLARE_API_TOKEN; see infra/cloudflare/)
```

**Scopes cannot be verified from a CLI** — there is no public API for the delegation table.
Admin console → Security → API controls → Domain-wide delegation.

**Sign in as `ismail@kattakath.com` to do it, and as nothing else.** It is the only account in
this fleet with Admin console access on `kattakath.com`. The Mac holds several Google logins, and the others cannot open that screen at all — notably a client-tenant
account, which *is* a full Workspace account with GCP access, but on a **different
tenant**. "Log in to Google and check" is therefore not a well-formed instruction here; most
of the answers are a permission error.

That tenant boundary is real and was measured rather than assumed: running a terranix app under
the client-tenant account's ADC on 2026-09-22 failed with
`does not have storage.objects.list access` on `kattakath-tofu-state` — a different Workspace,
correctly walled off from this project. The consequence worth keeping: **suspending
`ismail@kattakath.com` does not touch the client-tenant account**, because the single lever in
[`identity-and-offboarding.md`](identity-and-offboarding.md) is scoped to *this* domain. That is
correct, not a gap — the client identity is a different business's to revoke — but it means
the lever is one-per-tenant, and this fleet's Mac is signed into two.

**Expected state, as of 2026-09-22: the API clients table is EMPTY.** Any row appearing there is
a change worth explaining, and a row for `ws-domain-admin` means the latent risk in §2 just went
live — at which point §4 steps 2 and 3 become mandatory rather than precautionary.

---

## 4. Offboarding — the ordered version

[`identity-and-offboarding.md`](identity-and-offboarding.md) is right that suspension revokes
every *derived human login* with no checklist. This is the part that suspension does not cover:

1. **Suspend the Workspace account.** Everything in that document's table goes at once.
2. **Delete any USER_MANAGED key** on `ws-domain-admin` — the step the single lever cannot do.
   There is none as of 2026-09-22; confirm rather than assume:
   ```bash
   gcloud iam service-accounts keys delete <KEY_ID> \
     --iam-account=ws-domain-admin@kattakath-family.iam.gserviceaccount.com
   ```
3. **Check the Admin console delegation table** and remove any row for that client, so a future
   key cannot inherit the authority.
4. Then the "at leisure" hygiene in the identity doc.

**Steps 2 and 3 are the whole reason this page exists.** They are invisible from the repo and
they survive the single lever. With the delegation table empty they are currently cheap
insurance; if a row ever appears there, they become the difference between offboarding and the
appearance of it.

---

## 5. Never

- **Never create a second USER_MANAGED key** on a domain-wide-delegated account. The org policy
  `constraints/iam.managed.disableServiceAccountApiKeyCreation` blocks *API keys*, not service
  account keys — it will not stop you.
- **Never put a service-account key in `/nix/store`.** The store is world-readable. Keychain, or
  it does not exist.
- **Never widen the delegation scopes to "make something work".** A scope added for a one-off is
  permanent authority over every mailbox in the domain.
- **Never adopt the archived Workspace provider to automate this.** See the status line, and
  ADR-005 §3.3.

---

## 6. When this page is allowed to become code

ADR-005 §7's trigger: **Google ships a first-party Workspace provider, or the community fork
gains a second maintainer.** At that point §2 and §4 are the migration checklist, and this page
becomes the record of what was true before.

---

## 7. Gmail filters — the one declared piece (ADR-012 § 5 step 4)

Gmail filters and labels are declared with gmailctl, which is the narrow reopening of ADR-005
§3.3 that ADR-012 § 3 records. gmailctl touches filters and labels only, never the directory,
Drive or sharing, so everything above stays a runbook.

| Piece | Where it lives | Why |
|---|---|---|
| Filter file `config.jsonnet` | a Drive folder the operator symlinks to `$XDG_CONFIG_HOME/nix-config/gmail` (override: `GMAIL_FILTERS_DIR`) | it is data (senders, addresses), so it never enters the repo |
| OAuth client | Keychain items `GMAIL_OAUTH_CLIENT_ID` / `_SECRET`, through `secret exec` | one non-agentic Desktop-app client in an External-consent project (recreated 2026-12-28 after the old one was deleted past its 30-day restore); one source of truth |
| OAuth token | `$XDG_STATE_HOME/gmail-filters/token.json`, mode 0600 | gmailctl writes it as a file; local and not synced |

gmailctl expects `credentials.json` in its config dir. The wrapper writes it into a private temp
dir for each run and deletes it on exit.

```bash
gmail-filters login      # browser consent (scopes gmail.labels + gmail.settings.basic)
gmail-filters diff       # read-only: what apply would change. Empty output = in sync
gmail-filters test       # the file's own tests, offline
gmail-filters apply      # prints the diff, asks, then writes. Run diff first
gmail-filters download   # re-import the live filters; refuses to overwrite without --force
```

- **Edit the Drive file, then `diff`, then `apply`.** Imported 2026-11-03, and the first diff
  read clean. A filter or label made in the Gmail UI shows as drift that `apply` would DELETE:
  adopt it into the file first (2026-12-28: one filter and one label adopted, diff empty again).
- **In the daily drift check** as the `gmail-filters` stack (`gmail-filters-plan`). `gmailctl
  diff` exits 0 either way, so the plan maps non-empty output to drift (2) and a gmailctl
  failure to an error, never drift (`checks.<system>.gmail-filters-plan`). An expired token
  or a deleted OAuth client therefore pings the drift heartbeat's `/fail` daily.
- **New Mac:** recreate the symlink to the Drive folder, then `gmail-filters login`.

---

## 8. Chrome browser policy — the second declared piece (ADR-005 § 3.3)

Chrome on `macos` is a **managed browser** (Chrome Enterprise Core). Two halves are code, and
the rest of this section is what stays by hand.

| Piece | Where it lives | Declared? |
|---|---|---|
| Enrollment token on the Mac | `modules/darwin/chrome-enterprise.nix` (`local.chromeEnterprise`), agenix `chrome-enrollment-token.age` | **yes** |
| Force-installed extensions | `infra/google-workspace/chrome.nix`, the `gws-chrome` stack | **yes** — the one extension list |
| Browser settings on that unit (DevTools on forced extensions, telemetry off, URL collection off) | the same file, its `settings` list | **yes** — created by the stack, never set in the console |
| The unit that holds enrolled browsers | Admin console; its id is the repo variable `GWS_CHROME_ORG_UNIT_ID` | no — the role cannot manage units |
| The Chrome-only admin role and its assignment | Admin console > Account > Admin roles | no — needs a super admin |
| Minting or rotating the enrollment token | Admin console > Chrome browser > Tokens | no — no provider resource |

```bash
# Inside the devShell: it scopes ADC to this repo, and a bare run reads the global one.
nix develop -c secret exec GITHUB_TOKEN=gh:github.com:pat-kattakath -- nix run .#gws-chrome-plan    # read-only
nix develop -c secret exec GITHUB_TOKEN=gh:github.com:pat-kattakath -- nix run .#gws-chrome-apply   # asks for a typed yes
```

- **Credentials, no new secret.** The `google` provider mints a short-lived token for
  `ws-domain-admin` from the operator's ADC, inside the plan. `GITHUB_TOKEN` (the org's
  fine-grained PAT) lets `gh` read the two per-tenant ids (`GWS_CUSTOMER_ID`,
  `GWS_CHROME_ORG_UNIT_ID`). Neither id is committed.
- **The role is unit-restricted, and that was measured** (2026-11-15): reading the unit's
  policy returns 200, the same read on the root unit returns 403. If the second one ever
  returns 200, stop: the other accounts are then inside this credential's reach.
- **Bootstrap, once, by a super admin:** create a custom role with only Chrome Management >
  Settings > Manage User Settings; assign it to the service account; then tick the row and use
  **Change organizational unit** to restrict it. The console assigns at the root unit by
  default.
- **Adding an extension:** add its id to `created` in the stack file (no import block),
  `plan`, `apply`. An id already set in the console goes in `adopted`, so the plan imports
  it. An import of an id the unit does not have fails the plan.
- **Removing one is two steps, in this order:** delete the row in Admin console > Chrome
  browser > Apps & extensions, then drop the id from the stack. The API refuses to inherit an
  install type no parent unit sets, and the provider reports that destroy as done, so the
  reverse order leaves the extension forced while state says it is gone.
- **Never `tofu destroy`** this stack, for the same reason. To stop managing a row, `tofu
  state rm` it.
- **Machine policy reaches EVERY profile** on an enrolled browser, a profile signed in to
  another organisation included, and overrides that organisation's value for the same policy.
  Read that profile's `chrome://policy` before adding a policy beyond the extensions.
- **The stack is not the whole policy.** The root unit holds console-set policies that every
  unit inherits, and the role cannot read or write root. `gws-chrome-plan` reading clean says
  only that the stack's own rows match; `chrome://policy` on the Mac is the full list.
- **Adding a Chrome profile is blocked from root** (`BrowserAddPersonEnabled = false`). Lift
  it in Admin console > Chrome browser > Settings before re-adding a removed profile, the work
  profile included, then set it back.
- **Token rotation:** one active token per unit. Revoke in the console, copy the new one,
  re-encrypt the `.age` file. An enrolled browser keeps working; it holds its own device token.
- **After a console-side delete of the browser record,** Chrome will not re-enroll until
  `~/Library/Application Support/Google/Chrome Cloud Enrollment/` is removed.
- **New Mac, or a rotated host key:** re-key with `agenix -r` first (the token is encrypted to
  the host key). The new Mac enrolls as a second browser record; delete the old one.
- **No policy exists** for Violentmonkey's "Allow User Scripts" toggle. One click per profile.
