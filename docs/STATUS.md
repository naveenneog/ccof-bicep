# Current work

## Cloud Shell Stage 7 resume (2026-12-14)

**Active packet:** CLOUDSHELL-RESUME, [ADR 0044](adr/0044-arm-token-package-publishing.md).
Acceptance: preserve the working config-zip path; exercise the CA refusal fallback across
primary, standby and later updates; restore access/settings/fences; restore a local backup into
a clean checkout and continue the existing operator sequence. All regressions and CI precede merge.
Live Graph-dependent allowed-pilot acceptance remains separately reported, never inferred from
a successful code deployment. No new Entra grants or customer policy changes are authorised.

Deployment acceptance and full regression pass at runtime candidate `48b53d4`; publication is
tracked by [PR #36](https://github.com/naveenneog/ccof-bicep/pull/36).

- Shared publisher: 20 checks; quickstart: 38; updater: 45. The original CLI success path stays
  unchanged. Four loadable publisher mutations retain all 19 original checks and fail their
  intended assertions; the additional DNS-suffix RED loads 20 and fails only its new assertion.
- Full packet gate: 23 pass, two existing warnings, zero failures, one skip. Root regressions,
  typecheck and build pass. The separate admin suite passes 283 tests and its build.
- InfySim primary Stage 7 and standby Code/Verify pass with an injected CLI AADSTS53003 and real
  ARM-authenticated package uploads. The actual customer Conditional Access policy was not changed
  or reproduced.
- Windows/Linux operator suites pass. A live caller-/32 SCM window denies main-site ingress,
  saves its active snapshots in a local ZIP, publishes a package and restores normalized access
  with readback. The restored settings can still be Enabled if that was the original state.
- A data-only ZIP restore into a fresh checkout preserves the newer helpers and verifies the
  archived inventory. Dependency installation and the checked root build precede an executed
  Stage 7 preview and four real fallback deployments through the normal operator wrapper.
  Stages 0-6 are not reapplied.
- A clean release built from `48b53d4` updates all eight primary/standby apps, standby first.
  The existing native CLI adapter receives the injected stdout refusal; the shared publisher
  deploys every package. Final readback matches the original eight-app settings and normalized
  access, both standby worker fences stay true, every host is Running and expected functions
  and successful deployment records are present.

Runtime acceptance is separate: the actual Stage 8 attempt passes anonymous gateway/resolver
401 checks, then stops at the allowed request with 403 `permission_error`; its response says the
current lab pilot is not entitled. Read-only Entra validation independently reports 15 PASS and
six existing missing sync application-read grants across A/B. No grants were changed. Positive
pilot, remaining denied cases, admin checks and current-request model telemetry are not claimed
as passed. This does not block the scoped deployment correction; customer Stage 8 remains required.

Scoped council: Architect PASS (one publisher and existing adapters); Coder PASS (small shared
change, preserved CLI error/exit handling); QA PASS-WITH-NOTES (offline, mutation and real deployment
evidence above; positive pilot remains blocked); UX PASS (existing commands, checked build,
preview/approved-publisher branch and recovery ZIPs); Security PASS (ARM-discovered exact SCM DNS
suffix, deployment-specific same-host polling, no redirects/token logging, approved caller-only
window and restoration).

Upgrade impact: no runtime TypeScript, dependency manifest, app setting, Cosmos schema, permission
or default access-policy change. Operator helpers become versioned; explicit SCM windows still
change and restore only the settings captured in their snapshots.

## One-command code update (branch feat/single-update)

**Packet:** SINGLE-UPDATE ([UPDATE.md](runbooks/UPDATE.md), [ADR 0043](adr/0043-one-command-code-update.md)).

Acceptance:
- One build command produces a verified release.
- One update command deploys it to every app in both regions, preview by default:
  - public apps directly
  - private apps from inside the VNet (or opt-in temporary caller-IP access restored in `finally`)
- Settings and DR fences are proven unchanged.
- `-Rollback` works.
- CI/CD runs are opt-in and gated.
- Default CI runs are unchanged.

Proof: `pwsh tests/Test-CcofUpdate.ps1`, `pwsh tests/Test-CicdTemplates.ps1`, and `pwsh scripts/run-tests.ps1` with an isolated logged-out
`AZURE_CONFIG_DIR`. Not merged.

Live (MCAPS lab, INFSIM-STG-RG, 2026-12-13):
- Build took 700 s and produced 4 packages.
- The preview found 8 apps with the region B fences `true`. Region A private apps were refused from outside
  the VNet, and nothing was changed.
- `-Access Public -Region B -Apply`: 4/4 ok in 518 s; the fences are still `true`.
- `-Access Private -TemporaryPublicAccess -App resolver -Region A -Apply`:
  - The first try hit SCM 403 because the change had not propagated. Access was restored, and this led to
    the readiness wait.
  - The retry was ok in 156 s.
- All 8 apps' access settings match the pre-run snapshot. The only difference is on the resolver: the
  null default actions now read back as explicit `Allow`, which is equivalent.
- `-Rollback` refused with `no_previous_release`, as expected.
- Not run live: the in-VNet path (the update VM was deallocated).
## CI/CD with the Entra grants last (branch feat/cicd-entra-last)

**Packet:** CICD-ENTRA-LAST ([CICD-ENTRA-LAST.md](CICD-ENTRA-LAST.md)). Acceptance: with ntra.deferGrants: true
a Graph-less pipeline identity runs Stages 0-7 and DR; Invoke-EntraFinalize.ps1 lists and validates the Entra
admin steps; Invoke-StagedPipeline.ps1 resumes from blob state; GitHub Actions and Azure DevOps templates gate
with approvals; TLS 1.3 is configurable. Commits 304f2f7 (deferGrants), cc94ecf (resumable pipeline),
7b02b6 (TLS) and the templates commit. Proof: pwsh scripts/run-tests.ps1 with an isolated logged-out
AZURE_CONFIG_DIR. Not merged. Open: the APIM backend Tls13 key is unverified live, and no live pipeline run has
happened (infysim checks were read-only).
## Admin self-service operations

**Packet:** ADMIN-SELF-SERVICE, ADR 0041; implementation committed, release blocked. Acceptance: routing publication
verifies all configured gateways before ETag-guarded activation; Apply now runs only the active
worker pair and reports completion/freshness, not just HTTP acceptance; history previews and
validates a configuration-only restore without reviving retirement or rewinding spend/audit.
Each capability is independently optional, reports missing action and scope, and leaves unrelated
features working. Existing deployment settings default off. Private-runner lab update, negative
permission tests, existing-project regression and customer upgrade evidence are required before
release. Focused implementation commits: `32f1f92` (durable API), `642734b` (history),
`365eaf8` (console), `8ebb9e3` (routing), `cd8904a` (Apply), `97a571f` (private updater),
`1c0e314` (optional infrastructure) and `161d794` (host integration).
Host integration is `161d7948c80c63c742226512650ac4f913150562`; the subsequent
content-addressed rollback fix is `6cb2dc8` on `feat/admin-self-service-ops`.
The feature is not merged or release-approved. Both lab admin apps and all four workers are upgraded;
routing and history pass live. Positive Apply passes on a single-region deployment (below); the two-region lab positive Apply is still not run (SS-03, SS-04).

Positive Apply passes live in the Contoso lab (cnov25, single region, 2026-11-21). A runner VM created in
cnov25-vnet upgraded admin, sync and reconciler to `a4bae26` with Update-AdminFromVm. Stage 3 added the
adminConfig control role, and Stage 5 enrolled the one worker pair with the business timers on. The sync
identity holds Graph GroupMember.Read.All. Apply job `8ffa6bd4...` succeeded with real worker receipts. The sync
`applyControl` run `3c59c393-c1b8-4249-882c-46ac48427b7b` used Graph in apply mode and finished at 18:57:30.909Z,
equal to the job's `syncFinishedAt`. The reconciler `applyControl` run `44198891-7b59-4590-a61b-91fbdcdd1756`
wrote 3 states, valid until 19:08:10.249Z, equal to the job's `budgetValidUntil`. A replay with the same
Idempotency-Key returned the same job. A live defect was found and fixed: Stage 5 did not sync the Flex
triggers, so the reconciler's `applyControl` never ran until a manual `syncfunctiontriggers` call. Stage 5 now
syncs both workers' triggers (`tests/Test-Stage5AdminParameters.ps1`); the timers-off rerun exercised the fix
live. Afterwards the timers were set off again, and Apply reads `worker_fence_unverified` as designed. The runner
VM and its roles were deleted. Evidence: session `files/contoso-live/evidence/` (40-47 Apply, 50-55 rollback),
with every change in `files/contoso-live/CHANGES.md`. The two-region lab (SS-03) was not re-run.

SS-08 resolved (runner): the standby sync rollback was the Azure CLI's post-deploy health message on a successful
Flex deployment, not a deploy failure. `one_deploy()` defers those two exact messages to the polled readback for
worker packages only. `Test-AdminVmUpdate.ps1` 94/0 with mutations caught; packet gate exits 0. Code-review PASS-WITH-NOTES
(host-key message, fixed in the same packet), Security PASS. Live worker upgrade evidence follows below.

SS-13 (packaging): with SS-08 fixed, the B sync upgrade still failed `verify_host` and rolled back. The worker
ZIP built on the updater VM under `umask 077` had 0600 entry modes and no dot files; the good ZIPs are all 0644.
`New-CoreZip` now includes dot files and writes every entry as 0100644. `Test-PortalPackagePaths.ps1` passes, and
fails with the mode line removed. Council: Architect PASS, Coder PASS, QA PASS-WITH-NOTES (the Linux fixture now
asserts that chmod produced 0600), Security PASS-WITH-NOTES (`-Force` is not a secret filter; staging stays
package-only), UX N/A. Packet gate exits 0. Live (2026-11-20): the ZIPs rebuilt on the VM at `3b45d66` upgraded all four workers through the
private runner (`ALL_FOUR_PRIVATE_WORKER_UPGRADES_VERIFIED`); the six-app preservation audit passes. Apply negative passes
live: admin flag on without enrolled workers gives `worker_fence_unverified`, the POST returns 409, routing and history stay
available, and the revert reads back exactly. Positive Apply stays blocked on the sync Graph GroupMember.Read.All grant.

Current correction: the Cosmos SDK resolves a missing point read as a 404 response with no
resource. The job-store probe and first lease expected an exception instead. A faithful SDK
fixture reproduces both failures; normalization at those two create-on-miss reads preserves the
existing create/ETag/race handling. All 23 focused checks, 260 admin tests and admin typecheck pass.
A guard mutation fails both intended tests with all three storage tests loaded; restoring it passes.
Scoped verdicts: Architect PASS (same adapter boundary), Coder PASS (only missing-read handling),
QA PASS (faithful SDK RED, denial/conflict/lease checks and mutation), UX PASS (existing capability
states preserved); independent Security PASS, no vulnerabilities in the two-file correction.
Full packet gates 7 and 8 each exit 1: 22 pass, 1 fail, 1 skip and 2 warn. Their sole failed
check is `npm test` exceeding the unchanged 900-second limit; typecheck/build pass. Between
them, a timestamped full diagnostic run passes every suite in 932.6 seconds. Its largest stages
are existing DR Cosmos throughput (155.5s), Front Door safety (103.6s) and existing-network
(90.8s) tests; the updater suite takes 58.5s. Gate 8 runs without concurrent work and still
times out. No assertion, command, timeout or charter constraint is relaxed. Identified orphan
test-runner descendants from the timed-out gate are stopped by exact process ID. Further
retries stopped pending a scoped runtime investigation (SS-10). SS-10 is resolved by running the
PowerShell suites in parallel (`scripts/run-tests.ps1`, `tests/Test-RunTestsRunner.ps1`); packet
gate 9 exits 0 in 273 seconds with the unchanged limit. SS-09 is live-resolved (`0cc43c3` on
both lab admins). SS-11: Front Door WAF rule 931130 blocks backend registration (JSON `url`);
fixed in `infra/dr/frontdoor.bicep` with a single-rule, single-field exclusion; the lab WAF change took
~16 minutes to take effect after the PUT reported Succeeded. SS-12: the first live publish failed
`routing_readback_mismatch` because ARM GET returns unset backend properties as `null` (`title`; pool
`protocol`/`url`); read-back comparison now treats a `null` property as absent. SS-12 is deployed
to both lab admins; routing live acceptance passes; Coder, QA and Security review PASS. Routing
permission isolation passes live: with the APIM backend writer role removed, only `publish-routing`
becomes `permission_required` (naming `backends/read`/`backends/write` and scope) and publish
returns 403, while project, registry and history reads return 200; the restored role re-enables it
(evidence `selfservice-upgrade-evidence/perm-negative-20261119T191207Z`, session-local). Apply
acceptance stays blocked on SS-08 and on the Graph application permission for sync (PIM sign-in
blocked by Conditional Access in the lab).
Azure startup telemetry identifies SS-08's health component as `AzureWebJobsStorage` client
creation, not a missing module: host/script lifecycle are healthy and the disabled sync function
is indexed. Both sync host-storage client IDs match assigned identities. A prior-day query finds
no other matching error rows; that absence does not prove baseline health or a transient cause.
The bounded storage follow-up finds matching identity-based settings and Storage Blob Data Owner
for all four workers, and confirms B's VNet integration through raw ARM. VM-origin DNS/HTTPS
reaches B's approved blob endpoint; it does not prove worker-origin or deployment-time access.
The original client-construction exception remains unavailable. No role, network or identity
change is supported by this evidence; the read-only agent has released the private runner.
The updater VM is deallocated again, with power-state readback verified, while the local gate
blocks deployment. Current admin rollback ZIPs remain verified on its retained disk.

The integrated admin suite has **259 passing tests**; root Apply has **20 passing tests**.
Root typecheck/build and admin build including UI pass. The 12 browser scenarios were rerun
against the actual nested permission-error contract, with zero page errors; authentication/API
were synthetic, not live acceptance. Council-found regressions were reproduced before fixing:
transient receipt reads now retry without redispatching completed sync; native history denials
retain 403 and permission guidance; the console reads nested capability requirements. Registry
lease cleanup no longer masks the real result or original error.

| Council | Verdict |
| --- | --- |
| Architect | PASS-WITH-NOTES |
| Coder | PASS after fixes |
| QA | PASS-WITH-NOTES after fixes |
| UX | PASS-WITH-NOTES; inherited dense mobile touch targets |
| Security | PASS; no vulnerabilities reported |

The preceding `node .ironclad/gate.mjs --stage packet --json` at `dfda914` exits 1:
22 checks pass, 1 fails, 1 skips and 2 warn. Diagram checks, typecheck and build pass.
The sole failed check is `tests.run`. This fourth gate ran without a concurrent updater suite.
A full diagnostic `npm test` run then exited 1 after 852 seconds and identified the deterministic
failure: the unchanged live-Azure detector flags `apply-runtime.test.ts` importing the SDK-wired
worker adapter. All 84 updater checks pass in that diagnostic run. The preceding gate's missing
worker receipt remains intermittent and unexplained; scratch interference is not established.

The correction extracts configuration/default-off/error-isolation behavior into SDK-free
`apply-control.ts`; the existing adapter and function-app entrypoints retain their public
contracts, identity selection, Cosmos wiring and sanitized failure response. Offline tests
exercise the controller without importing the adapter. The live-Azure detector, charter and
all existing behavior assertions remain intact. Focused reproduction first fails on the Azure
boundary; after the correction, 37 Apply/live-gate checks, typecheck and build pass. Removing
controller validation causes the intended adapter-call assertion to fail with all five controller
tests loaded; validation is restored. Scoped reviews: Architect PASS (boundary and API retained),
Coder PASS (same adapter behavior), QA PASS (reproduction and non-vacuity), UX PASS (no UI change,
same unavailable state); independent Security PASS, no vulnerabilities.

The full packet gate at correction commit `474ec8a` now **exits 0**: 23 pass, 1 skip
(no lint command declared), 2 warnings (existing file-size and TODO budgets). `npm test`
passes in 884.3 seconds; typecheck and build pass. No detector, assertion, charter or timeout
was relaxed. This closes the offline gate blocker, not live acceptance. Private six-app
upgrades and optional-feature acceptance remain pending.

The first live A admin safe-upgrade attempt at pushed ledger commit `477ac4e` stopped
before build/deployment: the authentication guard used POST rather than the documented GET.
The same VM identity's read-only probe returns failure for POST and success for GET; this
is not a missing-permission finding. The corrected verb preserves the endpoint, guard hashing
and fail-closed behavior. A contract-faithful stub reproduces the failure with all 85 checks
loaded, including the named HTTP-method assertion; after correction all 85 pass. Scoped
reviews: Architect PASS (same boundary), Coder PASS (one read verb), QA PASS (live probe and
RED/GREEN), UX PASS (no interface change), Security PASS (same read scope, no values logged).
Full packet gate 6 at `e39482c` exits 0: 23 pass, 1 skip, 2 warn; `npm test` passes
in 877.9 seconds, typecheck/build pass. The pushed release is
`e39482c9ad08f58cebef13e5ef201d12a77b0bd5`. A admin's private safe upgrade now succeeds
with guardReadback true. Both authenticated existing-project reads retain HTTP 200 and
their original ETags; all three optional capabilities report disabled. Its submitted ZIP
is retained separately by app/SHA-256 before B's rebuild. B admin also succeeds with
guardReadback true and its own retained ZIP. Worker packages build with the three approved
reconciler inputs unchanged. The first standby sync deployment fails the platform health check;
the safe updater restores its exact approved previous package and verifies host HTTP 200 and
unchanged guards. No other worker is attempted. This is SS-08, not evidence of missing RBAC.

Routing/history opt-in changes only their two flags on each admin app; exact full settings
readback passes. History is available, Apply remains disabled, and existing projects still work.
Focused live history acceptance passes: before/after capture, preview, restore, unauthenticated
denial, 428 without If-Match, 412 with stale If-Match, and original configuration restored.
However, both admins' routing capability reports generic `feature_unavailable` without the
expected permission guidance (SS-09). The negative routing acceptance is failed, not covered
by the focused history pass. No optional APIM/Cosmos grant or Entra change has been made.
The updater VM remains running for read-only diagnosis; neither blocker is release-approved.

Private-lab preparation is verified, not new-feature acceptance:

- Six-app resource/settings/web backups are encrypted and round-trip verified outside git.
- Five new Approved/Succeeded private endpoints and DNS bindings complete all twelve admin/worker
  site/SCM private names. Both admin configurations return 200 from the runner; both existing
  projects returned authenticated 200 through Front Door before upgrade.
- Exact-app publisher assignments cover the existing six-app private updater. Five temporary
  container-scoped Blob Data Reader assignments recovered deployment ZIPs privately and were
  subsequently removed, with absence read back. No shared keys or public-access changes were used.
- ZIP SHA-256 and historical worker **directory digests** are distinct. Recovered archive contents
  match the historical worker records; B admin's retained submitted ZIP also has a file-content
  match. However, B's `kudu-state.json` active deployment IDs reference different archives from
  its saved Code records. Metadata alone does not establish which code is executing. This
  contradiction and A worker source-commit provenance must be reconciled before a safe upgrade
  (SS-06); no rebuilt package is being relabelled as the old artifact. Resolved by content-addressed
  rollback (`-PreviousSource Recovered`): the platform-active archive is the baseline, identified by SHA-256 only.
- Post-preparation reads compare every setting on all six apps against encrypted backups:
  unchanged, including A-active/B-disabled timers and disabled snapshotApply. Identity, ingress,
  VNet and selected private-publishing guards also match. No authentication changes were performed.
- The updater VM was restarted for the next private upgrade attempt. All five recovered
  rollback ZIP hashes and all twelve private DNS names were verified again. It must return
  to its original **deallocated** state when the attempt finishes or is blocked.
- Before-upgrade Front Door
  inference returned 200 for `INFSIMFD2` and 403 `permission_error` (not entitled) twice for
  `INFSIMPROJ`. Existing-project admin reads and inference are separate baselines; the latter
  refusal is not a new-feature regression and no membership was changed to make it pass.

Both sync identities have zero existing Graph application-role assignments. No Entra roles were
changed; real positive Graph sync/Apply acceptance remains blocked and snapshots are not a
substitute. Optional feature grants/settings and live publication/history/Apply checks remain
pending except for the verified history opt-in above. Both lab admins contain self-service code;
workers and customer rollout remain incomplete. CI/CD work remains deferred.

## Admin console onboards a Foundry backend

## Network diagram export hashes are platform-stable

**Packet:** NETWORK-DIAGRAM-EXPORTS (2026-11-19). Windows text-mode writes changed generated text
exports to CRLF while checked-in assets used LF, causing raw SHA-256 manifest mismatches despite
unchanged diagram content. Both generators now write LF, `.gitattributes` pins the generated text
assets to LF, and the asset test rejects CRLF. Acceptance: (1) run both documented generators with
`--png`; (2) `python tests/test_architecture_assets.py` passes, including hashes, line endings,
icon sources, network boundaries and preview dimensions; (3) `git diff --check` passes; (4) the
packet gate passes.

Verification: both generators and the targeted asset test pass; `git diff --check` passes.
The full packet gate at `474ec8a` exits 0, including the diagram checks. This packet is complete;
the LF fix was merged as `2941fc4`.

## Completed: Admin console onboards a Foundry backend

Merged to `main` in `13d8c67`.

**Packet:** ADMIN-FOUNDRY-ONBOARD (2026-11-08), ADR 0040. An admin can add a Foundry account that
the platform team already created (deployments, private endpoint, APIM role) without scripts or
Entra changes. Acceptance: (1) flag `ADMIN_BACKEND_ONBOARDING` off returns 404 for both routes and
changes nothing; (2) readers get 403; (3) preflight is read-only and reports each check (ID free,
account in scope, deployments present, private endpoint approved, every APIM identity holds a
Foundry role); (4) onboarding refuses (422) on a failed preflight, refuses (409) when an ID is taken
with a different URL; (5) otherwise writes every APIM backend, the descriptor (resolver verdict
`active`) and the registry entry, idempotently, and reports per-step results on a partial failure;
(6) one change-log entry and one audit line; (7) Stage 5 sets the flag from `admin.backendOnboarding`
(default false) and Stage 3 grants the admin `backends` data role only when it is true; (8) lab:
existing project (the lab's first project) keeps working; a second account is onboarded from the console and a
project routed to it answers through both regions.
## Standby Cosmos read region (decision only)

**Packet:** DR-COSMOS-READ-REGION (2026-11-07), lab finding on 94aeafa: resolver B reads Cosmos from
East US 2. Investigation (read-only): no Cosmos client sets `preferredLocations` and no region
setting exists, so the SDK reads from the first readable location (East US 2). An app setting in DR
Config alone would be a no-op; a fix needs a small source change in four clients plus Stage 5 and
DR Config settings and a republish. Recorded as ADR 0039 (proposed: accept for this release,
follow-up packet) and UNKNOWNS DR-BYO-24 (OPEN, owner decision). No code change.
## DR Network preflights the standby APIM SKU

**Packet:** DR-APIM-SKU-PREFLIGHT (2026-11-07), lab finding on 94aeafa. Network -Apply failed with
`ManagingVirtualNetworkConfigurationNotSupported` after it had already deployed private endpoints
and Functions VNet integration, because lab governance had scaled the standby APIM down to BasicV2;
Stage 6 decides APIM integration from the configured SKU, not the live one. Network preview and
apply now read the standby APIM first and throw `apim_sku_unsupported` (naming the SKU and the
fix: scale back to StandardV2 with the platform owner, rerun preview) before any what-if or write
unless the live SKU is StandardV2 or PremiumV2; a missing standby `apimName` throws
`standby_apim_unknown`. RED (`tests/Test-DrInfosysShape.ps1`, standby APIM BasicV2): 37 passed, 5
failed (preview ran what-if; apply deployed, integrated and recorded Network). GREEN: 42 passed.
`tests/Test-DrNetworkDns.ps1` asserted the exact preview call list (one what-if); it now asserts the
exact new list (GET standby APIM, then what-if), 17 passed. Runbook section updated.
## DR Code build staging out of the saved state

**Packet:** DR-BUILD-STAGING (2026-11-07), lab finding on 94aeafa. After Code, `Save-CcofDr`
archives were 82 MB / 41.7k files because `.dr-state/generated/packages` (per-app `npm ci` trees and
zips built by `Invoke-QsCode`) was archived; save and restore took about 5 minutes each in Cloud
Shell. Nothing under `generated/packages` is read by resume, Verify or Front Door: Verify reads ARM
and app settings, package digests are recorded in `standby.state.json` by `Save-DrPhase 'Code'`, and
the guide's restore list names no generated file. Code now calls `Remove-DrBuildStaging` right after
recording the phase (cleanup failure is a warning, Code stays complete); `admin.zip`, gateway config
and workbook files are kept. The Desktop guide `Save-CcofDr` tar also excludes
`./.dr-state/generated/packages` and `./.staged-state/generated/packages` (checked with Windows
bsdtar and GNU tar 1.35). RED: `tests/Test-DrStandby.ps1` 118 passed, 3 failed; guide harness 33
passed, 1 failed (archive listed both staging trees). GREEN: 121 passed; customer shape 37 passed;
guide harness 34 passed (the saved archive has no staging, restores, and Verify still runs).
## DR Front Door cleanup must not hide a phase failure

**Packet:** DR-FD-CLEANUP-ERROR (2026-11-07), council finding on 8bc6251. In
`infra/dr/Invoke-DrStandby.ps1` the `finally` block calls `Clear-DrFrontDoorStateEvidence`; an error
there (state lock held, invalid JSON, write failure) replaced the phase exception, hiding for example
a Cosmos partial-write `cosmos_throughput_readback_failed`. Cleanup errors are now caught separately:
after a phase failure the driver rethrows the original message with `frontdoor_state_cleanup_failed:
...` appended (nonzero exit); after a successful phase it reports the cleanup failure and exits 3.
RED (`tests/Test-DrCosmosThroughput.ps1`, unverified throughput update plus corrupted
`frontdoor-state.json`): 65 passed, 1 failed; the output held only the JSON parse error. GREEN: 66
passed; Front Door safety 85 passed; customer shape 37 passed. Council: Architect PASS, Security
PASS, UX PASS, Coder PASS; QA PASS-WITH-NOTES: the customer-shape Code phase stops at the package
build sentinel offline, so a real publish is proven only by the lab run.
## DR Cosmos offer name from real Azure

**Packet:** DR-COSMOS-OFFER-NAME (2026-11-07), part of release/dr-infosys-resume. Lab resume run on
8bc6251 stopped at Data preview against a real Cosmos account with `cosmos_throughput_invalid:
database 'ccof' returned an unexpected throughput resource ID or name`. Real Azure (CLI 2.92.0 and
REST) returns an internal offer ID such as `ieLG` as the throughput resource `name`, not `default`;
the ARM ID and `type` are stable. The offline mocks had restated the `default` assumption. Read-only
captures from the lab (database autoscale offer, dedicated container manual offer, shared-container
NotFound) are now sanitized fixtures in `tests/fixtures/dr-cosmos-cli`, and every Cosmos mock in
`Test-DrCosmosThroughput.ps1` and `Test-DrInfosysShape.ps1` uses that shape. The offer is now
validated by ARM ID (parent database or container path) and `type`
(`.../sqlDatabases[/containers]/throughputSettings`); a wrong parent, wrong type, missing type or a
non-throughput ID still fails closed. RED at 8bc6251 with the real-shape mocks: Cosmos 18 passed / 47
failed, customer shape 32 passed / 5 failed (the lab error). GREEN: Cosmos 65 passed, customer shape
37 passed. Audit of other mock-derived shape assertions against real lab reads: see
DR-BYO-21 and the release PR; no further mismatch found.
## DR customer-shape end-to-end regression

**Packet:** DR-SHAPE-E2E (2026-11-06), part of release/dr-infosys-resume. `tests/Test-DrInfosysShape.ps1`
drives `infra/dr/Invoke-DrStandby.ps1` Data (preview and apply), Shells, Grants, Config, Network,
Code and Verify offline against `tests/fixtures/dr-customer-shape`, a synthetic customer-shaped
deployment (every identifier fictional; stage hashes produced by the repo's own state functions):
deferred primary APIM named only by `apim.existing`, manual Entra, shared database throughput with
Azure-core multi-line NotFound per container, existing network in another resource group with only
Cosmos and blob zones, Foundry in another subscription without a private endpoint, public standby
Function Apps, and legacy Front Door approvals. Code stops deliberately at the package build (no
`dist/` or `npm ci` offline) after its access checks. RED at c3c462b: 20 passed, 17 failed (Data
NotFound; then `PrimaryApimId` empty for every later phase). With only the APIM fallback patched in
(diagnostic), 31 passed and 6 failed, including Foundry DNS zones in the Network parameters. The
Graph-write, throughput-write, public-Code and Front Door invalidation checks already held at
c3c462b; they guard against regressions. GREEN: 37 passed.
## DR Bootstrap preview what-if count

**Packet:** DR-PREREQ-COUNT (2026-11-06), part of release/dr-infosys-resume. Lab: existing-network
Bootstrap preview printed the what-if (two owned identity Creates) and then failed with "The
property 'Count' cannot be found on this object". The `if` statement result unrolled an empty
array to AutomationNull, and a single foreign change to a dictionary whose `Count` is its key count.
RED: `tests/Test-DrExistingNetwork.ps1` 102 passed and 3 failed (zero changes and one owned change
crashed; one foreign change reported `changes_existing_2`). GREEN: 105 passed. Every other
`.Count` in `infra/dr` already uses an `@()`-wrapped or typed collection; the DNS link list
was wrapped in the same way. APIM-ZR-04 documents the empty `zones` on a zone-redundant v2 APIM.
## DR Network DNS verification

**Packet:** DR-NET-DNS (2026-11-06), under review. When standby manages no Foundry endpoint, Network
must verify only its Cosmos/blob DNS links, including when older outputs contain unused Foundry IDs.
Missing or duplicate Cosmos/blob outputs must stop. Primary Stage 6 with a managed Foundry endpoint
must still require three distinct zones and fail on missing or unreadable links. Offline retries must
preserve matching existing endpoints and integrations; no live Azure operation is authorized.

RED: the actual standby driver failed on a nonexistent Foundry zone after simulated incremental
deployment and integration checks. Missing/duplicate Cosmos/blob and managed Foundry output cases
also failed before their guards. GREEN: `tests/Test-DrNetworkDns.ps1` 17 cases;
`tests/Test-StagedStages.ps1` 476 checks. Three loadable driver mutants and a compiling Bicep mutant
were caught and restored.
The full isolated packet gate and PR CI are required before this packet is release-ready.

Council (self-review): ARCHITECT PASS (existing Stage 6 boundary, only managed targets); CODER PASS
(stale outputs guarded, explicit incomplete-output error); QA PASS-WITH-NOTES (offline failure and
matching-state retry, no live provider observation); UX PASS (fresh-preview/partial-apply guidance);
SECURITY PASS-WITH-NOTES (approval unchanged, errors propagate, no Foundry connectivity claim).

## DR existing-network reuse

**Historical packet:** DR-BYO standby-only release (2026-11-06), in review. A standby deployment can reference an
existing VNet in a different resource group without deploying the VNet, subnets, NSG, DNS links
or peerings. The existing-network Bootstrap creates only the named standby identities; network
integration and private endpoint/DNS-record changes require explicit approval. The manual Entra
path remains available. Private Function App publishing and standby readiness are customer-side
gates that have not been verified here. No customer Azure changes are authorized by this packet.
**All Front Door operations are STOP** pending a separate safety release; the Front Door driver
integration tests are deferred to that release.

Standby-only offline checks: existing-network 83, prerequisites 55, standby 118 and staged stages
475 passed in the isolated checkout; ten separate readiness/approval mutants were caught and
restored. PowerShell parsing and the relevant Bicep builds passed. Front Door driver integration
cases are deferred, not passed. These checks are not customer acceptance.

Council (self-review, standby scope): ARCHITECT PASS (existing network referenced, not deployed);
CODER PASS (phase evidence and explicit approvals); QA PASS-WITH-NOTES (offline checks and negative
controls only); UX PASS-WITH-NOTES (manual handoff and explicit stop points); SECURITY
PASS-WITH-NOTES (private Function Apps, no automatic Graph grants, independent customer approvals).
All Front Door and live customer work remains outside these verdicts.

## Health and outage e-mail alerts

**Historical packet:** HA-1 (2026-10-30). Add-on over a finished deployment: `infra/monitoring/` creates
an action group, availability tests and metric/log alerts for the admin Health page's signals, all
named `<stem>-health-*` and tagged `ccof-component=health-alerts`. RED: `tests/Test-HealthAlerts.ps1`
failed before `HealthAlerts.psm1` existed; GREEN: 92 checks; 6 of 6 mutants caught. Live lab:
preview Create=23, apply created 23 owned resources (Azure then added its smart detection rule and
shared action group); re-apply changed only owned rules; test notification accepted; availability
results recorded with local authentication disabled; the sync failure alert fired on real
`graph_permission_missing` runs. `-Remove -Apply` returned the lab resource group to its prior
resource list (the add-on is not left deployed in the lab). No Stage 1-8 template, state or setting is touched; no Graph call.
## Stage 5 null admin gateway IDs

**Packet:** S5-NULL (2026-10-29). Fix only the generated optional admin gateway list, preserving
required identity validation and all valid IDs. RED: actual Stage 5 generated `[null]` for an omitted
property. GREEN: `tests/Test-Stage5AdminParameters.ps1`; existing staged contracts (458) and Stage 5
Bicep build/lint pass. Full public CI is required before merge. No Azure execution is authorized.
Council (self-review): ARCHITECT PASS (existing parameter contract); CODER PASS (filter at source);
QA PASS (RED/GREEN, null/invalid/disabled cases); UX PASS (no Apply recovery advice before reviewing
partial deployment); SECURITY PASS (required IDs rejected, no customer identifiers committed).
This packet's commit is the Git change containing this status entry.

## Stage 5 workbook ARM literal transport

**Packet:** S5-ARM (2026-10-29), implemented; full gate/PR CI pending. Given generated workbook strings beginning with `[`,
Stage 5 must transport them through its nested deployment without ARM expression evaluation or
changed displayed strings/digests. Preserve existing configuration and standalone workbook callers.
Offline compiled-template regression first; no live Azure/customer execution is authorized.

Proof: `tests/Test-WorkbookArmTransport.ps1` failed before the patch with
`workbook_arm_transport: serialize before the nested deployment`; now passes, including the unsafe
object negative control, real chargeback dropdown/digest, empty opt-out and legacy fallback.
`tests/workbook-build.test.ts`: 54 pass. `tests/Test-StagedStages.ps1`: 453 checks pass.
Offline Bicep build/lint: Stage 5, workbook, quickstart and manual configuration pass.
Council (self-review): ARCHITECT PASS (existing interface retained); CODER PASS (serialization at
the boundary); QA PASS (RED/GREEN and negative control); UX PASS (unchanged labels and recovery
instructions); SECURITY PASS (opaque transport, no credentials/customer identifiers).
This packet's commit is the Git change containing this status entry; no live acceptance is claimed.

## Documentation for new readers

Done 2026-10-24 and merged to `main`: README entry points, glossary, budgets page, historical
banners, link test, pseudonymous screenshots and the
[step-by-step deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) (see [CHANGELOG](CHANGELOG.md)).
Not done: the 85 older middle-masked Portal images under `runbooks/images/portal/` and splitting the
two long workbooks.

## Budget soft limit and spend pacing

**Packet:** BSL-1, merged to `main` on 2026-10-25.
Decision: [ADR 0035](adr/0035-budget-soft-limit-and-spend-pacing.md). Unknowns: BSL-01 to BSL-04.

Acceptance:
- Given pacing settings 80/W, when spend is below 80%, the ceiling is remaining / W minutes at the
  worst-case rate; from 80% on it is remaining / 2W, at least 1 while budget remains.
- Given either setting alone, the reconciler refuses to run and names the missing one; given neither,
  documents are as before.
- The gateway applies the resolver's ceiling as `ccof-limit-person-budget-pace` on its own key.
- `/usage` warns past the soft limit; the admin Reconciler/Budgets views show `warning`.

Proof (offline): root suite (one golden workbook digest updated for the KQL change), admin 121,
client 56, `tests/Test-StagedStages.ps1` 356 checks, quickstart 88 and steps 30, Bicep build;
13 mutants caught with an unchanged test count.
Live (lab, 2026-10-24): warning, pace and block observed; $25 budget ended at 108.1%, $35 at 106.0%
(ADR 0035 "Live test"). The ceiling is rounded down to a power of two after run 1. Run 3 ($15 load on
$37.11, $52.11 budget): warning at 81.9%, 205 pace 429s, block 5 s after exhaustion, final 100.3% ($0.18 over).
Open: BSL-05 (overshoot of about one burst of parallel streams). The per-request reservation was rejected in code review, and a per-person concurrency cap was measured not to hold streams (BSL-06); the remaining options need a product decision (UNKNOWNS BSL-05).

## Disaster recovery implementation

**Last completed packet:** DR-05R - coverage-aware continuity gate; committed as `25b77e7` on
`feat/dr-standby` (not merged). DR-02 to DR-04 and DR-06 (P0-P2)
are implemented and proven live, and merged to `main` on 2026-10-25; results in
[DR implementation](design/DR-IMPLEMENTATION.md#implemented-and-proven-2026-10-23).

**Historical packet:** DR-08 - full regional promotion and failback qualification. DR-13 and DR-14 are
resolved (2026-10-26): the Region B 504s came from the drill's own injected backend fault (removed),
and no October history is missing. Promotion uses the one-time baseline adoption in the
[ADR 0036 amendment](adr/0036-continuity-coverage-baseline.md#amendment-2026-10-26-one-time-baseline-adoption).
Observed on 2026-10-26: with both reconcilers fenced since 2026-10-25, 50 of 50 calls through Front
Door returned HTTP 503 `budget_state_stale` (fail-closed, ADR 0008).

Full-cycle drill, Fabrikam lab, 2026-10-26 (UTC; evidence in session files, not in git):

| Step | Result |
| --- | --- |
| Region B promotion | B reconciler on `d5e0108`, gate `on`: first write 06:46:02Z, 4 unmarked states adopted, 36 token-less failed calls reported, then gated writes every 2 minutes |
| Traffic on B | 50 burst calls: 19 × 200, 29 × 429 (Central US fallback rate limit, DR-16), 2 × 502 (member 0 resets, DR-15). 20 paced calls: 16 × 200, 4 × 502 (DR-15) |
| Workspace switchover | Operation 08:07:16-08:07:20Z, state `Active`; 6 of 6 new calls ingested (≤ 136 s). Ledger earliest row became 2026-10-25T07:23Z; B refused `spend_would_decrease` until failback (DR-17) |
| Workspace failback | 08:16:47Z; history from 2026-10-20 queryable again |
| Writer failback | B fenced, Cosmos write region East US 2 (74 s), A reconciler gate `on`; A writes from 08:22:44Z with markers matching (0 adopted) |
| Front Door failback | `RestorePrimary` deployed 08:25Z; A origin health 0 % until about 08:50Z, 100 % at 09:13Z (about 45 minutes; the drain took about 15) |
| Traffic on A | 50 paced calls: 47 × 200 (45 logged on A's local Foundry), 3 × 503 from Front Door during the origin change |

Not qualified for production while DR-15, DR-16 and DR-17 are open (UNKNOWNS).

DR-05R acceptance, complete:
- Given a request-free period or a first request later in a month, the gate does not refuse solely because no earlier model request exists.
- Given a model backend request without a matching LLM usage row, an LLM row without its gateway request, a request before the verified coverage start, or a state without the expected coverage marker, the gate refuses before writing.
- Given matching logs, a persisted coverage marker, and nondecreasing spend, the gate writes the reconciled states; an existing state with lower computed spend remains refused.

Implementation checkpoint (2026-10-26):
- The gate correlates backend-forwarded requests and LLM usage in both directions, records the
  verified period marker, and refuses unmarked or decreasing current-period states.
- The optional settings are wired through quick-start/staged Bicep, Core D2 answers, the standalone
  reconciler deployment and manual app-settings generation. Staged standby config preserves the
  canonical UTC timestamp.
- Focused continuity, settings, schema-validation and deployment-pass-through tests passed.
- Council: ARCHITECT PASS; CODER PASS; QA PASS; UX PASS (operator docs reviewed; no UI changed);
  SECURITY PASS (KQL inputs validated and no secrets added).
- `node .ironclad/gate.mjs --stage packet`: PASS; `npm test`, typecheck and build passed. The gate
  reported existing file-size warnings and open items for later DR packets. No Azure settings,
  routes or writers changed.

- Last lab read-back (2026-10-26T03:22Z): Cosmos writes in Central US; the Front Door primary
  origin still has the reversible drill fault; sync and reconciler timers are disabled in both
  regions; the Region B continuity gate is on. No workspace switchover, writer promotion or
  failback has been completed. The traffic drill has no retained screenshot.
- DR-13 follow-up: commit `a7d1672` makes the local routing publisher reject read-back mismatches in
  breaker interval, status ranges, trip duration and `Retry-After`. `tests/Test-ProjectRouting.ps1` passes 30 checks.
  This does not identify the timeout cause, queue a route revision after backend metadata changes,
  or change any live APIM setting.
- Final packet gate after this change passed (`npm test`, typecheck and build); the existing file-size
  and open-unknown warnings remain. The timeout investigation and metadata-only republish path are
  still open under DR-13. Update 2026-10-26: a breaker edit now queues a new revision for verified
  projects using the backend (UNKNOWNS DR-13); the `disabled with pool` and URL-only cases remain open.
- The latest read-only `Invoke-DrStandby.ps1 -Phase Verify` succeeded at 2026-10-26T04:59:27Z:
  four apps were listed, both Region B writers were off, and the APIM API path was present. The retry
  first exposed a legacy-config bug when the optional coverage property was absent; the local fix
  passes `tests/Test-DrStandby.ps1` (77 checks) and awaits the final packet gate and commit. The
  Verify phase made no Azure resource changes.
- **Current October limitation:** APIM service diagnostics were enabled on 2026-10-20T15:41:34Z. Both gateway tables have no rows before 2026-10-20, while October spend is already persisted. DR-05R must not infer that earlier traffic was absent. The current-month writer promotion remains blocked until that history is recovered or the period changes.
- **APIM B timeout finding:** 16 priority-1 timeouts and 15 Central US fallback responses were observed in the 2026-10-25 drill. The live breaker opens after one failure for two minutes and includes `Timeout`; the observed cadence is consistent with primary re-probes after the circuit resets. A controlled test must confirm that behavior. The primary timeout's cause and acceptable probe interval remain open.

- Admin 3.3.0: backend registry with optional circuit breaker, per-project failover, routing
  publication. Gateway forwards a verified project pool; sync/resolver carry `routeBackendId`.
- Fabrikam lab: Stages 5 and 7 deployed; SASLAB1 failover proven (primary broken, fallback served,
  restore, switch off). Contoso: P0-P2 in Central US verified. Third subscription: HTTP 403.
- Fabrikam full-DR lab: full-cycle drill on 2026-10-26; results in the table under "Active packet"
  above and in the [drill record](runbooks/DR-STANDBY-CLOUD-SHELL.md#11-live-drill-record-2026-10-2526).
- Standard v2 refused API policies over 16 KiB from 2026-10-23; the gateway policy now deploys as
  per-section policy fragments.

DR-01 completed scope:
- Contract: [DR implementation](design/DR-IMPLEMENTATION.md), merged to `main`.
- Project-specific failover is optional, off by default, and uses explicitly approved compatible
  backends. A circuit breaker detects failure; it is not itself a fallback endpoint.
- Identity, network, ownership and permission handoffs precede runtime deployment. Existing
  resources are read-only inventory until a separately scoped deployment adopts them.
- The implementation roadmap separates backend administration, routing, accounting, replicated
  data, regional deployment and a failover drill.
- Environment identifiers and discovery evidence remain outside public git.

Contract: [DR implementation](design/DR-IMPLEMENTATION.md). Decision:
[ADR 0034](adr/0034-dr-project-routing-and-prerequisites.md).
DR-01 is design and read-only discovery, not a DR deployment or a completed failover test.

Discovery, 2026-10-23:
- Fabrikam lab and Contoso subscription/tenant and exact resource reads passed using isolated profiles.
  Both APIMs are Standard v2 in East US 2. Foundry deployment lists contain two and zero models,
  respectively; listing a deployment is not a successful inference test.
- Supplied third subscription: subscription metadata and exact APIM/Foundry/deployment reads
  returned HTTP 403. CLI-cache refresh was stopped when it did not finish; direct ARM queries
  used a tenant-pinned token. No access grant or resource mutation was attempted.
- Private evidence: session `files\dr-implementation\*-inventory.json`.
- Later DR packets and their unresolved prerequisites remain pending. The independent `CCOF`
  generalization checkout is untouched.
- Documentation review: Coder PASS (self-review); local links and whitespace checks passed;
  `.ironclad/gate.mjs --stage pre-commit` passed with the existing file-size warning.
  This doc-only packet did not run the feature packet/release gate or claim live DR acceptance.

DR-02 acceptance (not implemented yet):
- Editor can register approved existing backend metadata; a reader cannot modify it.
- Endpoint/deployment/authentication/geography and ownership are validated; arbitrary resource
  provisioning and raw secret input are excluded.
- Concurrent edits require ETags, and every modification uses the permanent change record.
- Registration does not activate project failover or modify APIM until an authorized publication.

## Admin V3 user names (historical completed packet)

**Completed packet:** V3-names - Admin 3.1.0 displays current Entra names beside full object
IDs. Only admin code/package changed; no gateway, sync or reconciler code, config or deployment.
Manual upgrade: [VDI procedure](ADMIN-V3-VDI-UPGRADE.md); new permission: admin managed identity
Graph application `User.Read.All`, consent, `ADMIN_USER_NAMES_ENABLED=true`.

Evidence:
- 108 admin tests and the admin build pass. Package inspected for admin entry points/UI/KQL.
- Edge demo: names/full IDs on Overview, Developers, Budgets, Reconciler, Audit and Project Activity;
  Light/Dark/mobile; denied/disabled/unavailable/missing users retain IDs and cost figures.
- Integrated server/browser cache tests cover original expiry, clock skew, cache bounds, stalled
  requests and queue recovery. Provider errors are sanitized, with no names/UPNs in logs.
- Five PowerShell guide blocks parse; local links resolve; no guide commands were executed.
- Council: ARCHITECT PASS, CODER PASS, QA PASS, SECURITY PASS (independent reviewers);
  UX PASS (browser checks). Review found layered TTL and stalled-request edge cases; regression
  tests reproduced them before the fixes.
- Repository packet gate passes; existing file-size warnings remain.

The local ZIP is `ccof-admin-v3.1.0.zip` in this session's files
(SHA-256 `f25438c857b7058ec9bdc8b55c48491dc9d33b2e7f27fa1e0ce472a90e857554`).
No live directory lookup, customer deployment or Graph permission change was performed.

## Standard v2 and Foundry, two tenants (S3, complete with open items)

Verified 2026-10-20 in Fabrikam lab and Contoso ([report](STAGED-STDV2-RUNS-2026-10-20.md)).
Open: Graph application consent needs PIM activation in Contoso; Claude in Contoso needs a
non-sandbox subscription. Portal screenshots were recaptured live from the Fabrikam lab on 2026-10-24.


## Staged deployment, stages 0-8

**Completed packet:** S2 — staged entry points for stages 2-8 and a live end-to-end run.

Status: verified, 2026-10-20, in the new lab RG `ccof-staged-20261020-rg`
([report](STAGED-LIVE-RUN-2026-10-20.md)). The Stage 1 RG below was deleted first.

Open items:

- Private-only variant (StandardV2 APIM with VNet integration, private Function endpoints,
  in-network build agent) not run.
- New Entra registrations/groups not exercised (operator directory quota); merge path verified.
- Least-privilege identity per stage, timers, load and 10,000-project scale not tested.
- Admin console shows sub-cent costs as $0.00.


## Stage 1 resources-only live proof

**Completed packet:** S1 — Stage 1 resources-only live proof.

Status: verified, 2026-10-20. No later-stage deployment is active.

Acceptance:

- `infra/staged/main.bicep` and both parameter examples compile.
- Recursive template checks reject network attachments, role assignments, schema,
  application settings and code deployment.
- A new, empty lab resource group receives only the approved resource inventory.
- Live read-back verifies private/keyless settings and identity outputs; an ARM
  success is not runtime acceptance.
- The runbook states operator permissions, inputs, outputs, recovery and deferred work.

Source baseline: `b116f63`. Scope is Stage 1 only. Existing lab/customer resources,
Entra, application packages and permission assignments are outside the write boundary.

See [unknowns](UNKNOWNS.md) and [roadmap](ROADMAP.md).

## Evidence

- Azure deployment `stage1-proof` in the new lab RG succeeded.
- Read-back passed for all four services, private/keyless controls and the
  absence of application settings, schema and grants.
- The existing Bicep templates needed no provider-driven changes.
- A valid forbidden-role fixture was rejected by the existing contract test.
- `node .ironclad/gate.mjs --stage packet --json`: exit 0; full root tests,
  type-check and build pass. The pre-existing file-size warning remains.
- Admin build and all 95 tests pass.
- New runbook's three PowerShell blocks parse and local documentation links resolve.

Detailed [live report](STAGE1-LIVE-VERIFICATION.md) and
[commands/permissions](runbooks/STAGED-DEPLOYMENT-V2.md).
This packet's commit is the Git change containing this status file.
