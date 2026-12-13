# Change log

## Unreleased - Admin console QA fixes

- fix(admin): configuration history "Preview changes" and "Restore" returned 400
  `invalid_version_id` for every version, because the console percent-encodes `config:<hash>` and the
  API did not decode the path segment. The API now decodes it; a malformed escape still returns 400.
- fix(admin): a malformed escape in the console URL hash (for example `#/projects/%E0%A4%A`) left a
  blank page. The router now shows the "page not found" state.
- fix(staged): Stage 5 removed hand-added `ADMIN_GRAPH_ENABLED` and `ADMIN_USER_NAMES_ENABLED`
  because it replaces all admin app settings. New optional booleans `admin.graphEnabled` and
  `admin.userNamesEnabled` emit them; strings are refused before any deployment. No new permission
  is requested; Graph consent stays manual.
- fix(staged): Stage 5 likewise removed hand-added `ADMIN_RETAIL_PRICES_ENABLED`, `ADMIN_COST_SCOPE`
  and `ADMIN_HEALTH_TARGETS`. New optional `admin.retailPrices` (boolean), `admin.costScope`
  (subscription/RG ID) and `admin.healthTargets` (array of `{ name, url, keySetting? }`, using the
  server's https/Azure-host/30-target rules) emit them. Malformed values are refused before any
  deployment. Unset, false or empty values emit nothing, so the output is unchanged.
- feat(staged): the preview of any stage that deploys `sites/config/appsettings` (Stage 5) reads the
  live app settings and warns `appsettings_would_be_removed`, listing the names of live settings that
  `-Apply` would remove (values are never printed). If an app cannot be read, it warns
  `appsettings_preview_unavailable`. The check is read-only and `-Apply` is unchanged.
- fix(admin): the configuration history "Source version" column was always empty, because stored
  versions do not record a source ETag. The column is now hidden unless a row has one.
- fix(admin): a 412 conflict in the settings review dialog had no way forward. A "Reload latest
  version" button now discards the draft and refetches the project.
- fix(admin): at narrow widths (390px) the active project tab could sit outside the scrolled tab strip.
  The strip now scrolls it into view (horizontally only).
- fix(admin): on an empty overview, long breakdown and notice text overflowed their cards.
- fix(admin): backend `PUT /api/v3/backends/{id}` compared an untrimmed `If-Match`, so a padded valid
  ETag returned 412. The header is now trimmed like the project routes; a blank one returns 428.
- fix(admin): `POST /api/v3/routing/{id}/publication` accepted any project ID and retired projects.
  It now returns 400 `invalid_project_id` (same identifier rule as elsewhere, safe decoding) and
  409 `project_retired`, without writing.

### Upgrade impact

- All new Stage 5 keys are opt-in. With them unset, the parameters and Bicep output are identical
  (tested). Setting any of them changes the Stage 5 hash, so Stage 5 reruns.
- The preview warning only adds read-only `appsettings list` calls during preview. Apply, state,
  evidence files and app settings are unchanged.
- API (additive refusals only): backend PUT with a blank `If-Match` returns 428 instead of 412.
  Publication of a retired project returns 409, and a malformed ID returns 400 instead of 404/500.
  `infra/dr/Publish-ProjectRouting.ps1` lists active projects only, so it is unaffected.
- The UI changes are presentation only; no API, Cosmos schema or setting names change.
## Unreleased - Guided Foundry onboarding in the admin console

- feat(admin-ui): the Backends > Onboard Foundry account page is now a guided stepper (Before you start,
  Account details, Check, Onboard, Use it). Every failed check and every error code shows who must fix it,
  the fix, and copyable `az` commands (Azure RBAC only; no Entra or Graph permission). A 503
  `onboarding_misconfigured` now shows a setup guide naming the missing setting. API, settings, roles and
  defaults are unchanged; with `admin.backendOnboarding` off the button stays hidden.
- feat(admin-ui): APIM write fixes recommend the Stage 3-managed CCOF admin routing publisher role (rerun
  Stage 3 first, `az` lookup-and-assign as fallback). CCOF APIM Backend Writer is shown only as a collapsed
  legacy alternative.
- docs: [runbooks/FOUNDRY-ONBOARDING.md](runbooks/FOUNDRY-ONBOARDING.md) matches the in-console guide.

## Unreleased - CI/CD with Entra grants last (entra.deferGrants)

- feat(staged): `entra.deferGrants: true` lets a CI/CD identity with no Microsoft Graph permission run
  Stages 0-7 and DR. Stage 0 skips `/me` and the group reads. Stage 4 records the existing IDs with
  `verification: deferred`. Stage 5 workbook and Stage 7 (sync timer, no delegated snapshot) need no
  Graph call, and DR admin redirects are handed over. The configuration is refused without existing
  application IDs, with `sync.mode: delegated-snapshot`, with group members, or with `@me` editors.
- feat(staged): `infra/staged/Invoke-EntraFinalize.ps1` writes the exact Entra admin commands from the
  recorded state (Markdown and JSON). These cover enterprise applications, assignment required, admin
  roles, sync Graph application permissions (including region B), admin redirects and groups. With
  `-Validate` it checks them through read-only Graph and writes `entra-finalize.json`. See
  [CICD-ENTRA-LAST.md](CICD-ENTRA-LAST.md).
- feat(staged): `infra/staged/Invoke-StagedPipeline.ps1` runs the pending stages in order and skips
  each stage whose record is still valid (same configuration and dependency hashes). It pushes
  `state.json` to a blob container (`-StateUrl`, Entra ID auth) after every stage, including a failed
  one, so the next pipeline run resumes where the last one stopped. A changed stage reruns along with
  its dependents.
- feat(staged): TLS 1.3 for production, set in configuration (defaults unchanged). stage1.minTlsVersion: '1.3'
  sets siteConfig.minTlsVersion on every Function App, in region A and in DR region B.
  stage1.apimBackendTls13: true sets the APIM gateway custom property
  Microsoft.WindowsAzure.ApiManagement.Gateway.Security.Backend.Protocols.Tls13. That key is not
  in the 2024-05-01 REST reference, so treat it as unverified. Client-side TLS 1.3 is already on for every
  APIM tier and for Front Door. Front Door's minimum TLS policy applies only to custom domains, which the
  DR profile does not use. Stage 1 is create-only, so set these before the first deployment.
- feat(cicd): .github/workflows/deploy.yml (OIDC with environments as approval gates) and
  pipelines/azure-pipelines.yml (workload identity federation with ManualValidation@1) run Stages
  0-7 and DR region B. Every job resumes from the blob state. They end with the manual Entra steps
  artifact and a post-grant validation job. Private endpoints need a self-hosted runner or agent
  inside the VNet. Invoke-StagedPipeline.ps1 -SyncOnly pull|push moves the DR standby state as well.
- fix(staged): `Invoke-EntraFinalize.ps1 -Validate` looks up service principals with `$filter=appId eq '<id>'`. The `servicePrincipals(appId='<id>')` form was refused by the Azure CLI argument guard, which rejects parentheses, so every enterprise application showed as missing. Found in the infysim lab.

## Unreleased - Stage 3 routing grant readback

- test(self-service): `scripts/manual/Invoke-SelfServiceAcceptance.ps1` collects the two-region
  acceptance facts (workers, admin flags, routing grants, capabilities, and with `-Phase Apply` one
  Apply job, its replay, the standby read and the worker run lines); `SelfServiceAcceptance.psm1`
  returns the verdicts. `tests/Test-SelfServiceAcceptance.ps1` breaks each check once and expects only
  that check to fail. Runbook: ADMIN-SELF-SERVICE.md, "Two-region acceptance (SS-03)".

- fix(admin-ui): the Onboard Foundry account form lists the allowed accounts by name as buttons that fill
  the resource ID, and discovery scopes by resource group or subscription. It no longer prints every
  `ADMIN_RESOURCE_IDS` entry (APIM and Function App IDs included) as one unwrapped line over the next field.

- fix(staged): `admin-routing-grant.bicep` now outputs the subscription-scoped role definition ID
  (`/subscriptions/<id>/providers/Microsoft.Authorization/roleDefinitions/<guid>`), which is the form ARM
  returns for role assignments. The resource-group form from `role.id` made the Stage 3 `-Apply` readback
  fail with `expected one optional admin routing grant ... found 0` although the grant existed
  (Infosys STG, 2026-12-11). The assignment itself is unchanged.

## Unreleased - Positive Apply verified live (single region); Stage 5 syncs worker triggers

- fix(staged): Stage 5 `-Apply` now posts `syncfunctiontriggers` for the reconciler and the sync app before
  its settings read-back, and records `verify.triggerSync`. The `applyControl` timer is registered only when
  `CCOF_APPLY_WORKER_ENABLED=true`, and Flex Consumption had not scheduled it on the Contoso reconciler, so
  Apply stayed `worker_fence_unverified`.
- Live (Contoso lab cnov25, 2026-11-21): Apply job `8ffa6bd4...` succeeded with real `runSync` (run
  `3c59c393-c1b8-4249-882c-46ac48427b7b`) and `runReconciler` (run `44198891-7b59-4590-a61b-91fbdcdd1756`)
  receipts from the `applyControl` functions. Code was deployed through a private runner VM with
  Update-AdminFromVm. The two-region positive Apply is not yet run (SS-03).

## Unreleased - Apply now works on a single-region deployment

- fix(apply): the worker heartbeat, the active-pair proof and the admin capability refused fewer than two
  worker pairs, although Stage 5 accepts one. A single-region deployment with `admin.applyNow:true` therefore
  never wrote a heartbeat and reported `worker_targets_invalid` permanently. One approved pair is now accepted;
  the ADR 0041 rule is unchanged (exactly one enabled pair, every other pair fenced). See
  [ADR 0042](adr/0042-apply-single-region-worker-pair.md).

## Unreleased - Worker upgrade and Apply negative verified live

- The worker ZIPs rebuilt on the updater VM at `3b45d66` (SS-13 fix) upgraded all four lab workers through
  the private runner. Each host started, and the readback reported the expected package SHA-256 (Sync
  `e4fb18c2...`, Reconciler `5fcd37a3...`). The six-app preservation audit passed afterwards. SS-13 resolved.
- Apply negative: with `ADMIN_APPLY_ENABLED=true` and `ADMIN_WORKER_RESOURCE_IDS` on admin A and no enrolled
  workers, Apply reported `unavailable` / `worker_fence_unverified`; an Apply POST returned 409
  `feature_unavailable` and created no job; routing and history stayed available. The settings were then removed
  and read back equal to the pre-test collection.

## Unreleased - Packaging: worker ZIPs no longer depend on the build machine's umask

- fix(packaging): `New-CoreZip` writes every ZIP entry with mode 0644 and includes dot files
  (`node_modules/.bin`, `node_modules/.package-lock.json`). A worker ZIP built on Linux under
  `umask 077` had 0600 entries and no dot files, and the Flex host recycled after deployment
  (SS-13). Packages built on Windows and Linux now have the same file list and modes.

## Unreleased - Private runner: worker upgrades no longer roll back on the CLI start-up health message

- fix(runner): on Flex with managed-identity AzureWebJobsStorage, `config-zip` can report
  `Deployment was successful but the app appears to be unhealthy` or `Failed to fetch host key to
  check for function app status` after a successful deployment and exit non-zero (azure-cli
  `check_flex_app_after_deployment`; azure-functions-host #11782, #11636). For Sync and Reconciler
  packages, `admin-update.sh` now records the message and decides by the polled readback (functions,
  host, guard), which still rolls back on a real failure. Admin packages are unchanged. Resolves SS-08.
## Unreleased - Routing permission isolation verified live

- Removing the CCOF APIM Backend Writer assignment from admin A's identity on the standby APIM moved
  `publish-routing` to `permission_required` after about 2.5 minutes. The capability named
  `backends/read` and `backends/write` on that APIM. A publish POST returned 403
  `feature_unavailable`. Project, registry and history reads still returned 200, and Apply kept its
  existing state. Restoring the same assignment made routing available again after about
  1.5 minutes.
- Lab acceptance script defect: the post-run clean-up deleted the active pool and its members,
  which `failover.active` still referenced (state `disabled_with_pool`). The six backends were
  recreated from the run evidence. The clean-up now keeps the pool named by `failover.active` and
  its members. This affected only the session acceptance script, not product code.
- SS-12 review: Coder, QA and Security PASS (`aa0036d..0330179`).

## Unreleased - Routing publication verifies ARM read-back of unset properties

- The first live `publish-routing` job failed `verification/routing_readback_mismatch` after creating
  the member and pool backends in the first APIM. ARM GET returns unset backend properties as
  `null`: `title` on every backend, `protocol` and `url` on a pool. The read-back comparison only
  ignored `null` on `credentials`, `resourceId` and `circuitBreaker`. It now ignores a `null`
  property on any key; a `null` where a value is expected (for example `protocol`) still fails.
  New test in `admin/tests/self-service-routing.test.ts` failed before the change (SS-12).
- The lab WAF override from SS-11 took about 16 minutes to take effect after the PUT returned
  Succeeded.

## Unreleased - Front Door WAF lets the console register a backend

- Live routing acceptance found that registering a fallback backend returns Front Door's HTML 403.
  WAF logs show DRS 2.1 rule 931130 (remote file inclusion, off-domain link) matching JSON field
  `url` with score 5, which reaches the blocking threshold in Prevention mode, for scripts and
  browsers alike. `infra/dr/frontdoor.bicep` now overrides only rule 931130 to skip only the JSON
  body field `url`; every other rule still inspects it. Because the policy covers the whole
  endpoint, a gateway request body key named `url` is also exempt from 931130 only.
  `tests/Test-DrStandby.ps1` fails without the override and passes with it (122/122).
- SS-09 is confirmed fixed live: both lab admins run `0cc43c3` and report `publish-routing` and
  `history` available.

## Unreleased - Cosmos operation storage and live lab acceptance

- Corrected the job-store assumption that missing Cosmos point reads throw. The installed SDK
  returns a 404 response with no resource; both the initial probe and first project/registry lease
  now reach their existing create-on-miss branches. A faithful SDK fixture reproduces both failures;
  23 focused checks, 260 admin tests, admin typecheck and a valid guard mutation pass.
  Conflicting probe records, denied permissions and conditional lease writes retain their behavior.
  Five scoped council verdicts pass, including independent Security with no vulnerabilities.
  Full diagnostic tests pass in 932.6s, but packet gates 7 and 8 exceed the unchanged 900s
  test limit; typecheck/build pass. The correction remains uncommitted and undeployed.
  Runtime investigation is SS-10; no test, command or timeout is weakened.
- `npm test` runs the PowerShell suites in parallel, each with its own TEMP, printing output per
  suite in name order and failing when any suite fails (SS-10). The full packet gate passes in 273s
  instead of timing out at 900s; `tests/Test-RunTestsRunner.ps1` covers parallelism, isolation,
  order and failure exit codes, and catches both mutations tried.
- Both lab admins were privately upgraded at `e39482c`, with guard equality and retained ZIPs.
  Routing/history opt-in preserves all other settings. Live history capture, preview and restore,
  authentication/ETag/input negatives and existing-project/inference baselines pass.
  Routing acceptance remains failed pending a real retry after the storage correction.
- First standby sync upgrade fails platform health and automatically rolls back to its exact
  approved previous package; other workers remain untouched. Host telemetry identifies
  `AzureWebJobsStorage` client creation as the unhealthy component, with code indexed successfully.
  Matching storage identities/Blob Data Owner and current VM-origin private DNS/HTTPS checks do
  not recover the original host client-construction exception or establish a fix.
  The updater VM is restored to deallocated and read back. No Entra, authentication, public-access or writer-fence change;
  no new optional APIM/Cosmos grant. Customer rollout and CI/CD remain deferred.

## Unreleased - Private updater authentication guard read

- Corrected `authsettingsV2/list` from POST to the documented GET. A live read-only probe
  under the updater identity confirms the method mismatch; the safe upgrade stopped before
  build/deployment and no permissions were added. The offline stub now rejects POST and a
  method-specific assertion covers the read; 85 updater checks pass after the reproduced RED.
  Settings/auth/access hashing and fail-closed behavior are retained. The next full gate and
  private upgrade retry passed at `e39482c`: full gate exits 0, A admin guardReadback true,
  both existing project reads retain HTTP 200/original ETags, optional capabilities disabled.
  B admin also passes; worker deployment and complete opted-in acceptance remain pending as described
  above. Upgrade examples use absolute evidence paths.

## Unreleased - admin updater content-addressed rollback

- `Update-AdminFromVm.ps1 -PreviousSource Recovered`: safe upgrade and rollback can use the platform-active
  archive identified only by SHA-256 when its source commit is unknown; commit labels are refused (SS-06).

## Implemented, not released - Admin self-service operations (ADR 0041)

- Added independently optional console routing publication, guarded Apply now and immutable
  configuration history/preview/restore. Capability-local denials identify the required action
  and scope; missing optional access does not bypass mandatory authentication or audit.
- Routing verifies every approved gateway before ETag-guarded activation. Apply uses durable
  Cosmos requests and correlated worker receipts without enabling standby timers; transient
  receipt reads retry without redispatching completed sync. Restore validates current state
  without rewinding identity, retirement, spend, counters or audit.
- Added default-off staged/DR settings and scoped optional grants. Extended the existing private
  updater to explicit admin/sync/reconciler targets, approved immutable sources and verified
  retained-artifact rollback, without writing existing app settings or public-access controls.
  No new Entra app roles or Graph writes are required; existing sync Graph reads remain separate.
- Five-role council passes or passes with notes; admin 259, root Apply 20 and 12 synthetic-API
  browser scenarios pass. Diagram drift is fixed and recovered active ZIPs supply exact-byte
  rollback without claiming source provenance. Full diagnostic output identifies the fourth
  gate's deterministic failure: an offline Apply test imports the SDK-wired adapter. Extracted
  its controller into an SDK-free module without weakening the live-Azure detector; 37 focused
  checks, mutation control, typecheck/build and scoped reviews pass. The diagnostic updater
  suite passes 84 checks. The full packet gate at `474ec8a` exits 0 (23 pass, 1 skip, 2 warn);
  `npm test` passes in 884.3 seconds, typecheck/build pass. Positive Graph
  Apply acceptance also lacks the lab's existing Graph read grants. Lab admin deployment and focused
  history acceptance are recorded above; no customer rollout. CI/CD work is deferred.
  See STATUS and UNKNOWNS SS-03 to SS-09.

## 2026-11-19 - Make diagram export hashes platform-stable

- Windows text-mode writes produced CRLF in generated exports while checked-in assets used LF,
  causing raw SHA-256 manifest drift with no change to the diagram content. Both generators now
  write LF; `.gitattributes` preserves LF checkouts, and the asset test guards against CRLF.
- Both documented `--png` generators, `python tests/test_architecture_assets.py` and
  `git diff --check` pass. The full packet gate at `474ec8a` exits 0 after the separate offline
  Apply SDK-boundary correction described above. Diagram fix merged as `2941fc4`.

## 2026-11-08 - Admin console onboards a Foundry account (ADR 0040)

- Backends > **Onboard Foundry account** (off by default, `admin.backendOnboarding`) checks an existing
  account read-only (scope, deployments, approved private endpoint, APIM roles, ID free) and then adds
  the APIM backend in every region, the gateway descriptor and the registry entry. No scripts and no
  Entra change; idempotent reruns. Roles and config keys: ADMIN-OPERATIONS section 7.
- Onboard rereads each record before writing: an APIM backend, registry entry or descriptor claimed
  for another endpoint or token audience since Check returns `409 backend_id_conflict`, and an APIM
  backend that does not read back with the account URL returns `502 onboarding_incomplete`. A rerun
  with nothing to change is audited as `unchanged`. ARM list reads follow `nextLink` on
  `management.azure.com` only.
- The wizard locks its fields while a request runs; the Backends page shows why onboarding is
  unavailable when the capability check fails with anything other than 404.
- Security review fixes: an atomic create-only reservation (`onboarding-claim` document in the
  backend's partition) so two concurrent onboards cannot claim one ID for different endpoints; an
  APIM pool backend is a conflict and is never overwritten; `ccof-` and `onboarding-claim` are
  refused in any letter case; a rerun with a different descriptor returns `changed:false` with
  `differences`; missing settings return `503 onboarding_misconfigured`; an APIM `403` names the
  failed step and the missing action. ADMIN-OPERATIONS section 7 lists the refusals and how to
  release a reservation.

## 2026-11-07 - DR Network checks the standby APIM SKU before changing anything

- Network preview and apply stop with `apim_sku_unsupported` before any what-if or write when the
  standby APIM is not StandardV2 (or PremiumV2), instead of failing midway with
  `ManagingVirtualNetworkConfigurationNotSupported` after endpoints were created.
## 2026-11-07 - DR Code no longer leaves build staging in the saved state

- After a successful Code phase the standby driver removes `.dr-state/generated/packages` (npm
  trees and per-app zips); package digests stay in `standby.state.json`. Saved archives shrink from
  about 82 MB / 41.7k files and save/restore no longer takes minutes.
## 2026-11-07 - DR Front Door cleanup error no longer hides the phase failure

- If clearing Front Door verification after a standby phase fails (lock, invalid JSON, write error),
  the original phase error is kept and the cleanup error is appended as
  `frontdoor_state_cleanup_failed`; the run still exits nonzero.
## 2026-11-07 - DR Cosmos offer name from real Azure

- Data preview and apply accept real Cosmos throughput offers, whose `name` is an internal ID (for
  example `ieLG`) rather than `default`. The offer is checked by its ARM ID and `type`; wrong parent,
  wrong or missing type still fail closed with `cosmos_throughput_invalid`.
- Tests now use sanitized real `az` captures (`tests/fixtures/dr-cosmos-cli`) instead of assumed shapes.
## 2026-11-06 - DR customer-shape end-to-end regression

- New offline test `tests/Test-DrInfosysShape.ps1` with a synthetic customer-shaped fixture
  (`tests/fixtures/dr-customer-shape`) runs every standby phase from Data to Verify and checks: all
  primary stages load, the primary APIM comes from `apim.existing`, Network uses only the Cosmos and
  blob DNS zones, no Microsoft Graph or Cosmos throughput write, Code takes the public path, and prior
  Front Door verification is cleared. Each fixture shape trait is asserted so a regenerated fixture
  cannot silently lose it.
## 2026-11-06 - DR Bootstrap preview what-if count

- Existing-network Bootstrap preview no longer fails after printing the what-if with "The property
  'Count' cannot be found on this object" when no what-if change is foreign (lab: only new identity
  Creates). The foreign-change list is now always an array, so one foreign change is reported as
  `whatIf:changes_existing_1` and no longer as the number of its keys. DNS link evidence is also
  always an array. Offline tests cover what-if results with zero changes, one owned change and one
  foreign change.
- UNKNOWNS APIM-ZR-04 records why a one-unit Standard v2 standby APIM with `zoneRedundant: true`
  shows an empty `zones` property; no code change.
## 2026-11-06 - DR Network Foundry DNS scope

- Network checks Cosmos and blob zone links, but does not invent or read Foundry zones when it
  manages no Foundry endpoint. It also tolerates unused Foundry IDs from older deployment outputs.
  Both required Cosmos/blob IDs must be present and distinct. When a Foundry endpoint is managed,
  three distinct zone IDs and successful link reads remain required. This does not verify
  connectivity to an existing primary-region Foundry endpoint.
- An offline partial-apply retry fixture covers matching endpoints and already-integrated Functions
  and APIM; reconcile real resources and review a fresh preview before any approved retry.

## 2026-11-06 - DR Cosmos throughput and existing primary APIM

- Data previews database and dedicated-container offers, including mixed shared/dedicated throughput.
  It recognizes the documented missing-offer error and Azure-core multiline form only with verified
  resources and consistent diagnostics; unexpected errors stop. Throughput reductions and manual
  migrations require explicit approval, and serverless conversion requires a fresh preview.
- With a blank primary Stage 1 APIM ID, standby resolves a complete `apim.existing` reference using
  the staged driver's logic. It prints the resolved ID for review, rejects missing, invalid or
  conflicting references, and does not ask an operator to edit state.
- Offline actual-driver tests cover both fixes, negative cases and mutation checks. Live response
  behavior and the configured primary APIM still require owner verification.

## 2026-11-06 - DR existing-network and manual Entra safety

- Standby can select an existing VNet in a separate resource group. Bootstrap validates its
  network and DNS prerequisites, reuses existing identities and deploys only missing identities.
  Existing-network integration, private endpoint/DNS changes and initial public APIM creation
  require separate operator approvals; private Function Apps are not opened for publishing.
- Manual Stage 4 group metadata is used without a deployer Graph call. Private publishing checks
  each app's approved endpoint and SCM DNS/TCP path; this preflight is not end-to-end readiness.
- Standby apply and Verify attempts invalidate stale phase, dependent and Front Door verification
  records before Azure work; previews leave them intact. Network and public-ingress approvals apply
  in both network modes, and Shells refuses to reopen a private existing Function App. The standby
  template supports StandardV2 and refuses PremiumV2 before deployment.
- This is a standby-only release. The Front Door driver and its related runbook are not part of it:
  **all Front Door operations remain STOP**, including primary recovery, until a later safety release.
  The new readiness helper and state invalidation do not make the older Front Door driver safe.
- Offline tests and negative controls cover standby guards. Front Door driver integration cases are
  deferred to the follow-up release. No customer deployment or private publishing has been tested;
  see the [standby runbook](runbooks/DR-STANDBY-CLOUD-SHELL.md).

## 2026-10-30 - Health and outage e-mail alerts (add-on)

- New `infra/monitoring/Invoke-HealthAlerts.ps1` with `health-alerts.bicep`: an add-on applied after
  Step 8 (with or without Front Door) that e-mails an action group when a service stops answering or
  reports failures. It covers the admin Health page's signals: availability tests through Front Door
  or directly (APIM status, admin console, resolver 401), APIM 5xx, backend 5xx and capacity, gateway
  503 `entitlement_unavailable` rate, gateway telemetry silence, Function App 5xx and exceptions, sync
  run failures, reconciler run failures (for example `ledger_continuity_gap`) and staleness, Cosmos DB
  429, 5xx and availability, Foundry server errors and Front Door origin health and 5xx.
- Preview runs what-if; any Delete, or any Create or Modify of a resource that is not
  `<stem>-health-*` with the tag `ccof-component=health-alerts`, stops the run. `-TestNotification`
  sends a test e-mail; `-Remove` deletes only the owned resources. Azure Resource Manager only, no
  Microsoft Graph; Monitoring Contributor on the resource group. Runbook:
  `docs/runbooks/HEALTH-ALERTS.md`.
- `tests/Test-HealthAlerts.ps1`: 92 offline checks with a stub `az`; mutants of the what-if,
  probe, ownership, receiver and tag guards are caught.
## 2026-10-30 - Step 4 manual checklist names the enterprise applications

- With `entra.manualVerification`, the Step 4 checklist asks the Entra administrator to confirm a
  service principal (enterprise application) for the gateway and resolver (and admin) registrations.
  Without the resolver's, APIM's managed identity cannot get a resolver token and the gateway answers
  503 `entitlement_unavailable`; without the gateway's, user tokens fail.
- `tests/Test-StagedStages.ps1` 471 checks (1 new); its mutant is caught.

## 2026-10-29 - Step 8 gatewayUrl must end with apim.apiPath

- `acceptance.gatewayUrl` is refused unless it ends with `/<apim.apiPath>`. Case: a value missing the
  slash between host and path (`https://<host>.azurefd.netanthropic`) passed the earlier check and
  named a host that does not exist.
- `tests/Test-StagedStages.ps1` 470 checks (3 new); the path check's mutant is caught.

## 2026-10-29 - Front Door with an existing APIM in a region

- `infra/dr/Invoke-DrFrontDoor.ps1` works when a region uses an existing APIM. Stage 1 records
  `apimId` and `apimGatewayUrl` only when it creates the APIM, so for an existing APIM both were empty
  and the driver stopped with "Cannot bind argument to parameter 'PrimaryApimHost' (or
  'PrimaryApimId') because it is an empty string". The driver now takes the APIM resource ID from the
  staged config `apim.existing` (subscriptionId, resourceGroup, name), as stage 1 itself does, and
  reads the gateway URL from Azure Resource Manager. The same applies to region B. If the APIM or its
  gateway URL is still unknown, the driver stops with a message naming the region.
  Behaviour is unchanged when the state has both values.

## 2026-10-29 - Front Door in front of the primary region before region B exists

- `infra/dr/Invoke-DrFrontDoor.ps1 -PrimaryOnly` deploys, approves and verifies Front Door Premium with
  region A's APIM and admin origins only, so users can be given the permanent Front Door host before
  the DR standby region is built. Before: the driver stopped when region B's state was missing.
- Profile, endpoint, origin group, route, WAF and security policy names depend on `frontDoor.stem`
  only, so a later run without `-PrimaryOnly` adds region B's origins behind the same host.
  `Approve` and `Verify` expect two connections in this mode and four otherwise; `frontdoor-state.json`
  records the mode, and a mode change clears earlier approvals and verification.
- `Lockdown`, `DrainPrimary` and `RestorePrimary` refuse `-PrimaryOnly` and a primary-only state.
  Without the switch, parameters and validation are unchanged. Offline tests only; no Azure call.
  [Runbook](runbooks/DR-FRONT-DOOR.md#5-primary-region-first).

## 2026-10-29 - Step 8 can test the address users are given

- New optional `acceptance.gatewayUrl` (`https://<host>/<apiPath>`, no trailing slash or `/v1`).
  When set, staged Step 8 sends its gateway requests there, for example to a Front Door host, instead
  of the APIM URL recorded by Step 5. The configuration is refused for http, a trailing slash or `/v1`.
- `tests/Test-StagedStages.ps1` 467 checks (9 new); three mutants caught. Docs:
  [deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 8.

## 2026-10-29 - Stage 5 omits null optional admin gateway IDs

- An omitted `admin.gatewayResourceIds` became `[null]` in the generated parameters because
  PowerShell's `@($null).Count` is 1. ARM then refused `join(adminGatewayList, ',')` while writing
  admin settings. Stage 5 now removes null/non-string/blank optional entries and omits an empty list.
  Valid IDs and their order are unchanged; malformed nonblank APIM IDs are rejected, not hidden.
- Stage 5 also refuses a missing/malformed required Stage 4 admin client ID before writing settings.
  Offline actual-Stage-5 parameter regression fails on the original code and covers missing/null/mixed
  lists, valid IDs, malformed IDs and disabled admin. No live Azure/customer deployment was performed.

## 2026-10-29 - Stage 5 workbook strings stay literal across ARM deployments

- Stage 5 serializes workbook content before passing it to the nested workbook deployment.
  Previously ARM interpreted the Period dropdown's JSON-array string as a template expression,
  refusing even a no-`Apply` preview with `InvalidTemplate`. No Graph/RBAC change is involved.
- The workbook module accepts the serialized string without parsing/re-escaping it. Existing object
  callers retain their original serialization default; generated artifacts, configuration files and
  content digests are unchanged.
- Offline regression checks the compiled Stage 5 boundary and legacy fallback, rejects the original
  object transport as a negative control, and round-trips the actual chargeback dropdown/digest.
  [Recovery commands](runbooks/DEPLOY-STEP-BY-STEP.md#step-5-configure-the-apps-and-the-gateway).
  No Azure/customer command was executed.

## 2026-10-29 - Step 7 for an operator without a Microsoft Graph token

- With `entra.manualVerification`, staged Step 7 skips the delegated group snapshot, which needs the
  operator's Graph token, and leaves group membership to the sync timer (Graph application permission).
  Step 7 refuses `sync.mode` `delegated-snapshot` in this mode. Before: Step 7 failed with
  `snapshot_failed` after publishing the code.
- `tests/Test-StagedStages.ps1` 458 checks (5 new); four mutants caught. Docs:
  [deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 4.

## 2026-10-29 - Steps 4 and 5 for an operator without a Microsoft Graph token

- New optional `entra.manualVerification` (`confirmedBy`, `confirmedOn`). With it, staged Step 4 makes no
  Microsoft Graph call: the preview prints the Entra checklist with this deployment's IDs and admin host,
  and `-Apply` records the configured application and group IDs (`verification: manual`). The
  configuration is refused without every `entra.existing` ID and `groups[].groupId`, or with group members.
  Case: a Conditional Access policy refused the operator's Graph token in Cloud Shell (`AADSTS53003`).
- Step 5 reads the APIM identity's client ID from Azure Resource Manager (`identities/default`) instead of
  Microsoft Graph; lab check: the same client ID as Graph's `appId`. Workbook group names fall back to
  `groups[].groupDisplayName` when Graph is not readable.
- `tests/Test-StagedStages.ps1` 453 checks (11 new); five mutants caught. Docs:
  [deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 4.

## 2026-10-28 - Azure CLI token route for Claude Code, VS Code and Desktop setup

- `scripts/client/Set-ClaudeCodeGateway.ps1` and `Set-ClaudeDesktopGateway.ps1` accept
  `-TokenSource AzureCli` (default `Helper`, unchanged). The helper they write is the existing
  auto-sign-in CMD (`docs/examples/az-gateway-token-auto-login.cmd`) filled with the tenant and gateway
  scope from `config.json`; Claude Code and VS Code call it through `apiKeyHelper`, Desktop as a
  helper-script credential (always helper-script on this route, 300-second timeout for the first sign-in).
  The client file is checked without Node.js; Desktop uses the documented helper-script keys when Node.js
  is absent. `scripts/client/tests/Test-GatewayClients.ps1` 38 checks (5 new).
- Lab check: the generated helper returned a gateway token through the Azure CLI, and Claude Code 2.1.272
  answered through APIM with it. Desktop and a first interactive sign-in on a user laptop not run.
- [User onboarding](runbooks/USER-ONBOARDING.md) section 3.C documents the route.
## 2026-10-28 - Developer sign-in without an http://localhost redirect

- New optional `entra.browserSignIn` (default `true`). With `false`, Step 4 requires only the Windows
  broker redirect on the gateway app, and Step 7 writes `browserSignIn: false` into the client file;
  `ccof-token login` then uses the Windows broker and, without it, device code instead of the browser
  loopback. Default behaviour is unchanged. `https://localhost` does not replace `http://localhost`:
  MSAL Node 7 listens only on `http://localhost:<port>` and refuses other redirect URIs outside the broker.
  Client tests 61 (4 new), `tests/Test-StagedStages.ps1` 442, `tests/Test-QuickstartClient.ps1` 21;
  six mutants caught. Docs: [deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 4,
  [user onboarding](runbooks/USER-ONBOARDING.md), [clients](CLIENTS.md).
## 2026-10-28 - Step 4 verifies registrations an Entra administrator configured

- Staged Step 4 sends a Microsoft Graph change to an existing app registration or the admin enterprise
  application only when a required setting is missing (identifier URI, scope, v2 tokens, redirects,
  preauthorized clients, app roles, assignment required). Before, it always sent them, so an operator who
  is not an owner received `Authorization_RequestDenied` (HTTP 403) even when an administrator had set
  everything (customer deployment, 2026-10-28). `tests/Test-StagedStages.ps1` 437 checks; four mutants caught.
- [Deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 4: Portal steps for an Entra administrator,
  and the Graph Explorer steps that grant the sync managed identity `GroupMember.Read.All` and
  `User.Read.All` (no Portal page exists for that grant).
## 2026-10-27 - Live run of the scripted DR phases; ledger fix for abandoned calls

- Live lab run with `main` fc53154 ([DR standby runbook](runbooks/DR-STANDBY-CLOUD-SHELL.md) section
  12.3): `Status`, the four `Promote` refusals, `Fence` (130 s), the Cosmos DB move (67 s), `Promote`
  (129 s) and `Failback -MoveCosmos` (219 s) worked as documented; the reconciler handed over from
  region A to region B and back with gate `passed`. `Enable-WorkspaceReplication.ps1` enabled replication
  on a test workspace in 71 s with SKU and retention unchanged; Azure refuses `-Disable` within one hour
  of enabling, and `-Disable` after the hour read back `enabled: false` in 7 s (`provisioningState` `Disabling`).
- Ledger: a client disconnect before any backend response (APIM `ResponseCode` 0, no
  `BackendResponseCode`) is now a failed request, so the continuity gate exempts it when it has no
  tokens. Before, four abandoned test calls made region A's gated reconciler refuse
  `ledger_attribution_missing`. [ADR 0036 amendment](adr/0036-continuity-coverage-baseline.md#amendment-2026-10-27-client-disconnect-before-a-backend-response);
  workbook digests updated in `tests/chargeback-shared-queries.test.ts`; UNKNOWNS DR-20 (cancelled
  streams) opened.
- Admin updates from a VM run live: Part A in about 10 minutes, `Update` 225 s, public access stayed
  `Disabled`. Fixed: `npm ci` at the repository root before the admin build on a fresh clone; the
  `publicNetworkAccess` read; runbook note on `""` with `az.cmd` on Windows. UNKNOWNS DR-19 resolved.
## 2026-10-27 - Admin publishing before Lockdown, admin updates from a VM, workspace replication script

- [ADR 0037](adr/0037-admin-publishing-after-front-door-lockdown.md) decision revised by the owner:
  the admin code is published before Front Door `Lockdown`. After `Lockdown`, deployment Step 7 and
  the DR `Code` phase read the admin app's `publicNetworkAccess` and, when it is `Disabled`, skip the
  admin package with the warning `admin_public_access_disabled` instead of failing with HTTP 403
  (`Publish-StgAdminPackage`, `infra/staged/Staged.Application.ps1`). `tests/Test-StagedStages.ps1`
  433 checks; four mutants caught.
- New `infra/admin/Update-AdminFromVm.ps1` (phases `Setup`, `Check`, `Update`) and
  `infra/admin/vm/admin-update.sh`: admin console updates and fix patches from a Linux VM inside the
  VNet, driven by Run Command from Cloud Shell; the VM builds the pushed commit with
  `admin/Build-AdminPackage.ps1` and publishes it with OneDeploy through a `sites` private endpoint.
  New runbook [ADMIN-UPDATE-FROM-VM.md](runbooks/ADMIN-UPDATE-FROM-VM.md) with the one-time setup
  and the per-update steps. `tests/Test-AdminVmUpdate.ps1` 35 checks (bash with stub commands, Git
  Bash and WSL); thirteen mutants caught. Not run against Azure (UNKNOWNS DR-19).
- `.gitattributes`: `*.sh` checked out with LF line endings.
- [ADR 0038](adr/0038-ledger-after-mid-month-switchover.md) option 1 implemented:
  `infra/dr/Enable-WorkspaceReplication.ps1` turns on workspace replication with a full-object PUT
  and prints the first whole billing month in the replica. `Invoke-DrFailover.ps1 -Phase Status`
  prints that date and warns `workspace_replication_partial_month` or `workspace_replication_off`.
  `-Disable` turns replication off the same way (DR-CLOUD-SHELL Undo).
  `tests/Test-WorkspaceReplication.ps1` 31 checks; ten mutants caught.
- Runbooks: [deployment](runbooks/DEPLOY-STEP-BY-STEP.md) Step 1 (replication when DR is planned)
  and Step 7 (admin skipped after Lockdown); [DR-CLOUD-SHELL](runbooks/DR-CLOUD-SHELL.md) Step 5 uses
  the script; [DR standby](runbooks/DR-STANDBY-CLOUD-SHELL.md) `Code` and `Status`;
  [Front Door](runbooks/DR-FRONT-DOOR.md) sections 2 and 3; [admin operations](runbooks/ADMIN-OPERATIONS.md).
## 2026-10-27 - Decisions on ADR 0037 and ADR 0038; Promote with region A unreachable (DR-18)

- `Invoke-DrFailover.ps1 -Phase Promote -SourceUnreachable '<reason>'`: when region A's settings
  cannot be read, Promote stops by default (`source_unreachable`, exit 3). With a reason of 10 or more
  characters (for example the Service Health incident ID) it promotes region B without fencing
  region A and records the reason, the read error and the time in the evidence file. Region A is
  read again before the gate is set and before region B is enabled; a region A that answers with a
  writer enabled stops Promote. `-Phase Status` reports `region_<A|B>_unreadable` instead of failing.
  `tests/Test-DrFailover.ps1` 73 checks; seven mutants caught. UNKNOWNS DR-18 resolved;
  [ADR 0036 amendment](adr/0036-continuity-coverage-baseline.md#amendment-2026-10-27-promote-with-region-a-unreachable).
- [ADR 0037](adr/0037-admin-publishing-after-front-door-lockdown.md) accepted: admin code is published
  from a host inside the VNet; temporary public access only with a recorded approval and a scripted
  re-disable; no Front Door route to the deployment endpoint. Until the private path exists, admin
  code is published before `Lockdown`.
- [ADR 0038](adr/0038-ledger-after-mid-month-switchover.md) accepted: workspace replication is enabled
  during the initial region A deployment; a Cosmos DB spend checkpoint is the planned durable fix.
  UNKNOWNS DR-17 stays open until it ships.
- Runbooks updated: [DR design](DR-ACTIVE-PASSIVE.md) failover step 6,
  [DR standby runbook](runbooks/DR-STANDBY-CLOUD-SHELL.md) section 12.1,
  [Front Door runbook](runbooks/DR-FRONT-DOOR.md) section 3.
## 2026-10-26 - Lessons from the first customer deployment; Front Door runbook

- Staged driver (`Read-StgConfig`): a trailing comma is reported as `staged configuration is not
  strict JSON` with the parser's line number; `privateDnsZoneIds` placed under `network` instead of
  `network.existing` is named instead of failing with `Cannot index into a null array`; the client
  aliases (`client.models`) are checked at Stage 0 with the same rule Stage 7 applies when it writes
  the client file. `tests/Test-StagedStages.ps1` 366 checks; six mutants caught.
- [Deploy CCOF step by step](runbooks/DEPLOY-STEP-BY-STEP.md): offline configuration check before
  Step 0, Cloud Shell `AZURE_CONFIG_DIR` and path errors, ephemeral Cloud Shell sessions (saving and
  restoring `.staged-state` with `tar`), and the errors met in the customer deployment.
- New [Front Door runbook](runbooks/DR-FRONT-DOOR.md) for `Invoke-DrFrontDoor.ps1` phases with the
  lab's measured times.
- Proposed decisions: [ADR 0037](adr/0037-admin-publishing-after-front-door-lockdown.md) (admin code
  publishing after Front Door lockdown) and [ADR 0038](adr/0038-ledger-after-mid-month-switchover.md)
  (budget ledger after a mid-month workspace switchover, UNKNOWNS DR-17).

## 2026-10-26 - DR-13: a backend breaker edit queues a project routing revision

- `PUT /api/v3/backends/{id}` with a changed `circuitBreaker` now moves each active, `verified`
  project whose pool includes that backend to the next revision (`pending publication`), so the
  publisher creates new pool members with the edited breaker. The verified pool serves until then.
  Each project write is ETag-guarded with a change record and audit line
  (`v3/backends/routing-revision`); the response lists `routing.queued` and `routing.failed`.
- Not moved: edits that leave the breaker unchanged, projects already pending, and projects with
  failover off (ADR 0034). Still open (UNKNOWNS DR-13): a `disabled with pool` project switched back
  on with the same fallbacks reuses its old pool, and a URL-only edit queues nothing.
- Code: `admin/src/backend-routing.ts`, `admin/src/v3.ts`; three new tests in
  `admin/tests/backend-routing.test.ts`. Runbooks: ADMIN-OPERATIONS backend failover,
  DR-CLOUD-SHELL 6.1. No live Azure state changed.

## 2026-10-26 - Optional APIM zone redundancy

- New optional `stage1.apimZoneRedundant` (staged) and `standby.apim.zoneRedundant` (DR standby),
  default `false`. `true` creates a new Standard v2 or Premium v2 APIM with `properties.zoneRedundant`
  (API `2025-03-01-preview`); the default path is unchanged and keeps API `2024-05-01`. The staged
  reader refuses a non-boolean value or a SKU other than `StandardV2`/`PremiumV2`; both readers print a
  warning for fewer than two units. Stage 1 verify and the DR Shells phase read the setting back.
  Zone redundancy is set only at creation ([enable availability zones](https://learn.microsoft.com/azure/api-management/enable-availability-zone-support)).
  Not deployed live; see UNKNOWNS APIM-ZR-01 to APIM-ZR-03.

## 2026-10-26 - Staged driver: existing-APIM diagnostics and outbound integration

- Added two optional flags under `apim.existing`, both default `false`. The driver changes a
  customer's existing APIM only when one is `true`; before this, both steps were manual for an
  existing APIM, which in a customer deployment on 2026-10-26 led to hand-run commands.
- `configureGatewayDiagnostics`: Stage 5 creates or updates the diagnostic setting
  `ccof-gateway-logs` (`GatewayLogs`, `GatewayLlmLogs`, resource-specific tables) to the Stage 1
  workspace, as `infra/staged/apim-service.bicep` does for a new APIM, and reads it back. A setting
  of that name sending to another workspace stops the stage with `apim_diagnostics_conflict`.
- `integrateOutboundVnet`: Stage 6 integrates the existing APIM on `network.existing.apimSubnetId`
  through the same ARM PATCH used for a new APIM (`az apim update` is not used: it sets the identity
  to None without `--enable-managed-identity true`, azure-cli `apim/custom.py`). The APIM's SKU is
  read at run time and must be Standard v2 or Premium v2; the identity must still be
  system-assigned afterwards. `Read-StgConfig` refuses non-boolean flags, a missing or
  other-subscription APIM subnet, `network.mode: create`, and the flags together with a new APIM.
- With either flag off, the Stage 1 and Stage 5 previews print a one-line note naming the manual
  step. Docs: [DEPLOY-STEP-BY-STEP](runbooks/DEPLOY-STEP-BY-STEP.md),
  [STAGED-DEPLOYMENT-V2](runbooks/STAGED-DEPLOYMENT-V2.md#configuration-file).


## 2026-10-26 - DR-08: scripted promotion and failback

- Added `infra/dr/Invoke-DrFailover.ps1` (functions in `infra/dr/DrFailover.psm1`) with phases
  `Status`, `Fence`, `Promote`, `Failback` and `RemoveAdoption`. Each phase except `Status` previews
  without `-Apply`, reads back every app setting it changes and writes an evidence file. Promote refuses
  while Region A writes or while Cosmos DB does not write in Region B, and sets the continuity gate and
  coverage start before enabling Region B. Failback fences Region B first; a stop at any later step
  leaves both regions fenced. Cosmos DB moves only with `-MoveCosmos`; Front Door and the workspace
  switchover are not changed (the workspace calls are printed). Steps:
  [runbook section 12](runbooks/DR-STANDBY-CLOUD-SHELL.md#12-scripted-promotion-and-failback).
- Added `failover.ledgerCoverageStartAt` to `dr.config.json` (canonical UTC milliseconds).
- Tests: `tests/Test-DrFailover.ps1`, offline with a fake `az`. Not yet run against Azure.
## 2026-10-26 - DR-08 full-cycle lab drill

- Ran failover, Region B promotion, workspace switchover, and failback to Region A in the Fabrikam lab.
  Results are in [STATUS](STATUS.md#disaster-recovery-implementation). New open items: DR-15 (Region B to
  East US 2 Foundry connection resets), DR-16 (fallback capacity), DR-17 (a mid-month workspace
  switchover leaves the ledger incomplete). DR-04 resolved.
- Failover runbook step 4: the switchover REST call needs a JSON content type and body `{}`.

## 2026-10-26 - Continuity gate: one-time baseline adoption

- Continuity gate: an unattributed ledger row for a failed request with no token count of any kind
  (a backend timeout or connection failure, which never carries the gateway's attribution trace) is
  reported as `unattributedFailedRequests` and no longer refuses. Other unattributed rows still
  refuse. The reconciler reads the ledger's `requestFailed` column; an answer without it is treated
  as unknown.
- Fixed: the reconciler refused `RECONCILER_LEDGER_COVERAGE_START_AT` as stored by App Service. The
  platform drops zero milliseconds (`…34.000Z` reads back as `…34Z`), and the parser required exactly
  three fractional digits. Both continuity timestamps now accept a UTC `Z` instant with or without
  fractional seconds and are compared in normalized form.
- Added `RECONCILER_LEDGER_BASELINE_ADOPT`. With the gate `on` and a value equal to
  `RECONCILER_LEDGER_COVERAGE_START_AT`, a run accepts current-period budget states that have no
  coverage marker and stamps the marker on every state it writes. A different marker, a log gap,
  unattributed usage and a spend decrease still refuse. The run line reports
  `continuityBaselineAdopted`. Decision: [ADR 0036 amendment](adr/0036-continuity-coverage-baseline.md#amendment-2026-10-26-one-time-baseline-adoption).
- Resolved DR-13: the Region B 504s in the 2026-10-25 drill came from the drill's injected backend
  address; the backend was restored on 2026-10-26. Resolved DR-14: activity-log evidence shows no
  model API existed on the lab gateway before diagnostics began.

## 2026-10-26 - DR-05R: coverage-aware continuity gate

- Replaced month-start and recent-event heuristics with bidirectional correlation checks between
  backend-forwarded model requests and LLM usage rows, a verified diagnostics-coverage start, and a
  persisted period marker. Quiet periods and late first requests no longer fail solely for lacking
  an earlier event.
- Added `RECONCILER_LEDGER_COVERAGE_START_AT`. Gate-on settings require a canonical UTC millisecond
  timestamp; current-period budget states without the matching marker and any spend decrease remain
  fenced.
- Passed the optional gate and coverage settings through quick-start/staged Bicep, Core D2, standalone
  reconciler answers, and manual app-settings generation. Config validators reject a missing or
  malformed coverage start before deployment.
- No live Azure settings, routing or writer state changed. The lab's existing October states remain
  blocked because diagnostics began after the month started and no coverage marker was persisted.

## 2026-10-26 - DR-08: verify circuit-breaker settings on publication

- APIM route read-back now verifies breaker interval, ranges, trip duration, `Retry-After` handling
  and failure count before accepting a published project revision. This is required to verify any
  future timeout-cooldown adjustment; `tests/Test-ProjectRouting.ps1` covers mismatched read-back.
- A backend breaker metadata change does not automatically queue a new project routing revision;
  toggling an unchanged pool can reuse its prior revision. The runbook warns operators not to assume
  a metadata-only change was applied. No live breaker setting changed.
## 2026-10-26 - Current full-DR lab state and writer fencing

- The guide and DR status ledger now record the 03:22 IST readback: Front Door's primary-origin drill fault remained active, Cosmos wrote in Central US, both `syncEntitlement` and `reconcileBudgets` timers were disabled in A and B, and B's continuity gate remained `on`. The workspace switchover window had not opened; its earliest time is 2026-10-26T07:09Z (12:39 IST). No writer promotion or failback is claimed; the last workspace readback at 01:50 IST showed no switchover, and the eligibility time had not arrived. No drill screenshot was retained; sanitized query results are documented instead. Documentation only; no code or live Azure state changed.

## 2026-10-26 - Region B 504 evidence in the DR standby guide

- [Section 11.2](runbooks/DR-STANDBY-CLOUD-SHELL.md#112-traffic-to-region-b) records the gateway-log result: 16 HTTP 504s on region B (2026-10-25T19:21:04Z-19:48:42Z), all on the priority-1 backend member, `request-forwarder` / `backend` / `Timeout`, no `BackendResponseCode`; the same window had 15 HTTP 200s from the Central US fallback and one from the priority-1 member. This narrows the symptom only; root cause and why the fallback was not selected on each 504 are unknown, and region B remains not qualified. Documentation only; no identifiers added.

## 2026-10-25 - DR standby region guide for Azure Cloud Shell

- New runbook [DR standby region in Cloud Shell](runbooks/DR-STANDBY-CLOUD-SHELL.md): prerequisites, durable (`clouddrive`) state, a field-by-field `dr.config.json` reference with a complete valid example, P0-P2 and the region B driver phases (`Data`, `Shells`, `Grants`, `Config`, `Network`, `Code`, `Verify`) as preview then `-Apply`, resuming after the 20-minute timeout, and post-checks.
- Scope stated in the guide: the region B driver has only offline tests and no recorded live run; Front Door Premium, end-to-end failover and failback, and the production continuity gate are not done. The serverless-to-provisioned Cosmos change is one-way. Documentation only; no code changed.

## 2026-10-25 - DR-05: ledger across two gateways, continuity gate

- Reconciler: optional `RECONCILER_LEDGER_GATEWAY_RESOURCE_IDS` (comma-separated, 1-4 distinct APIM resource IDs). `RECONCILER_LEDGER_GATEWAY_RESOURCE_ID` stays valid; with both set the single ID must be in the list, otherwise the run logs `settings_invalid` with `RECONCILER_LEDGER_GATEWAY_RESOURCE_IDS:single_not_in_list`.
- `analytics/ledger.kql`: `CcofUsageLedger` takes one APIM ID or a comma-joined list, filters with `in~`, and keeps one row per `gatewayRequestId`, so a request in both gateways' logs counts once. The workbook and admin chargeback digests change with the ledger text.
- Workbook answer `gatewayResourceIds` and admin setting `ADMIN_GATEWAY_RESOURCE_IDS` (same rules); without them the workbook and admin queries are unchanged.
- Deployment: `reconciler.ledgerGatewayResourceIds` (quick-start/staged Bicep, Core D2), `gatewayResourceIds` (reconciler answers), `ledgerGatewayResourceIds` (manual helpers). Without a list the rendered settings are byte-identical (`tests/Test-DrLedgerGateways.ps1`). The standalone reconciler package now includes `dist/contracts`.
- Initial continuity gate implementation, off by default, used month-start and recency heuristics.
  Those checks were replaced by DR-05R on 2026-10-26; see the entry above.

## 2026-10-25 - Two-region backend failover drill

- [Drill record](DR-NOVICE-WALKTHROUGH-2026-10-25.md#two-region-backend-failover-drill-central-us-account-in-a-second-subscription): SASLAB1's fallback moved to a Foundry account in Central US in a second subscription of the same tenant. When the primary answered 404, the breaker opened and Central US served 22 of 26 calls; traffic returned to the primary after the fault.
- Fix (N-20): a primary that does not answer never opened the published breaker, which counted only response codes; an unreachable primary timed out on every call (0 of 4 failed over). `infra/dr/ProjectRouting.psm1` now publishes `failureCondition.errorReasons` `BackendConnectionFailure` and `Timeout` with every enabled breaker and treats a member without them as unverified. Two new checks in `tests/Test-ProjectRouting.ps1` (26 pass); each was shown to fail with its line removed. Live: Central US served 9 of 12 calls with `errorReasons`; revision 4 published by the fixed publisher failed over after 2 timeouts. Pools verified earlier keep the old breaker until a new revision is published ([DR runbook 6.6](runbooks/DR-CLOUD-SHELL.md#66-drill-prove-that-a-fallback-serves-workstation)).
- [DR runbook](runbooks/DR-CLOUD-SHELL.md): 6.1 covers a fallback account in another subscription and the region-shared Claude quota (N-23). The new 6.6 is a reversible drill that changes the pool member URL. A rejected private endpoint connection cannot be approved again (N-21), and deleting a deployment or lowering its capacity did not cause a failover (N-22).

## 2026-10-25 - DR walkthrough from the documentation

- [DR walkthrough](DR-NOVICE-WALKTHROUGH-2026-10-25.md): a first-time operator followed the README and linked guides in Azure Cloud Shell. In the Fabrikam lab, P0-P2, per-project failover and workspace replication were applied; D1-D6 remain unavailable. In a fresh Contoso sandbox, Stages 0-8 were applied (Stage 8 from the workstation); P2 and workspace replication were applied; the sandbox had no Claude deployment, so there was no positive model call. 19 issues are logged with screenshots and fixes; the main blockers are standby identity grants, provisioned Cosmos and missing D1-D6 tooling.
- The walkthrough caught a false Stage 1 verification failure: Flex returned a null subnet when no VNet integration was configured. `Get-StgSite` now normalizes the value; a regression test failed before the fix and 357 staged checks pass after it (commit `088e400`).
- The second Contoso run also exposed missing admin-app preauthorization for Microsoft Azure CLI. `admin.extraAllowedClientIds` was set and Stages 4, 5 and 7 reapplied before the workstation Stage 8 run. Eight pseudonymised Cloud Shell screenshots cover the Contoso deployment and DR results; OCR of all 195 repository images finds no real identifier.

## 2026-10-24 - Step-by-step deployment guide

- BSL-06 measured on a temporary lab probe API (deleted afterwards): APIM `limit-concurrency` releases
  its slot when a streamed response's headers arrive, so a per-person concurrency cap does not bound
  BSL-05 bursts. ADR 0035 and UNKNOWNS updated.
- Portal routes gain live captures of the Register an application, New Group and Create a private
  endpoint forms and of the Logs page in KQL mode.

- Novice review (council): 16 findings addressed. The guide now covers the APIM choice (`apim.existing`
  or a new public bootstrap), the 3-8 character prefix, creating the resource group before the Step 1
  preview, the Portal deployment-name limit for Step 1, the complete Entra script for all three
  registrations (run in the Contoso test tenant and deleted), a full Step 6 build and check, the
  Application Insights read needed by Step 7, and a configuration-driven Step 8 with telemetry by
  request ID. Placeholders in commands use `REPLACE-...`, which `cmd.exe` does not treat as redirection.
- Lab brought to the branch head: Stage 3 added one missing Cosmos data-role grant; Stage 5 replaced
  the gateway policy that still carried the rejected BSL-05 reservation; Stages 6, 7 and 8 verified.
  SASLAB1 STD limits and person budget restored to their values before the budget tests
  (person 500,000 and group 2,000,000 tokens a day; 25,000 CCU a month); Stage 8 showed
  `person-quota-remaining 499980`.

- [Deploy CCOF step by step](runbooks/DEPLOY-STEP-BY-STEP.md): steps 0-8, each with what it does, the
  permission needed, the driver command, Azure CLI commands, the Portal route and a check with
  screenshots. README and the runbooks index point to it first.
- Run screenshots are read-only driver previews of every step against the Fabrikam lab (2026-10-24),
  in the current step numbering. Read-only Azure CLI commands from the guide were run against the lab;
  the Entra `az ad` and Graph commands were run in the Contoso test tenant and the objects deleted.
- Nine more Portal pages captured live (subscription access, resource providers, resource group,
  APIM, Foundry, Cosmos, APIs, group members, custom template deployment). The pseudonym map now also
  covers the operator's surname, email domain and avatar initials, and an abbreviated sandbox
  subscription name in one earlier image; an OCR sweep of all 161 repository images finds no real
  identifier.

## 2026-10-24 - Documentation for new readers, pseudonymous screenshots

- README: what CCOF is, how it works in five steps, a "which guide to read" table, one current-release
  table and four screenshots. New [glossary](GLOSSARY.md) and [budgets and spend pacing](BUDGETS.md).
- Superseded pages carry a **Historical**, **Design record** or **Test record** line at the top;
  the runbooks index gives the reading order. The Portal deployment workbook has a linked module list.
- Main guides state Admin 3.3.0 and who uses them; references to an unpublished commit were removed.
- 35 links to unpublished ADRs, status pages and images became plain text; `tests/docs-links.test.ts`
  fails on any relative Markdown link or image that does not resolve.
- Screenshots: stage-run and budget-test terminal captures re-rendered from the original transcripts,
  admin console recaptured read-only from the Fabrikam lab (writes blocked), and 13 Portal pages
    captured live from the signed-in Fabrikam lab Portal on 2026-10-24, each checked for its expected
    value, with page text replaced by pseudonyms before capture. Names, IDs, subscriptions and hosts are pseudonyms of the same shape; OCR of all 55
  changed images finds none of the real values. Lab environments are named Fabrikam lab and Contoso.

## 2026-10-24 - Budget soft limit and spend pacing

- [ADR 0035](adr/0035-budget-soft-limit-and-spend-pacing.md): the gateway did not apply the
  reconciler's per-minute ceiling (BSL-01), so budget overshoot was bounded only by the ledger delay.
- Reconciler: optional `RECONCILER_SOFT_LIMIT_PERCENT` and `RECONCILER_PACING_WINDOW_MINUTES`.
  The ceiling spreads the remaining budget over one window, and over two from the soft limit on.
  `budgetState` gains `softLimitPercent`/`softLimitReached`; the budget log line gains `softLimitReached`.
- Gateway: keeps the resolver's ceiling in its cached decision and applies
  `ccof-limit-person-budget-pace` (key `pb:<project>:<oid>:<ceiling>`).
- `/usage` and `ccof-usage` show a soft-limit warning; admin Reconciler/Budgets show `warning`.
- Paced ceiling rounded down to a power of two, so the gateway's pace counter key changes only when
  the remaining budget halves. Live runs: $25 budget ended at 108.1%, $35 at 106.0% (ADR 0035).
- Live run 3 on the lab: $15 load against a $52.11 budget ended at 100.3%; warning at 81.9%,
  205 pace 429s, block 5 s after the budget was marked exhausted (ADR 0035).
- Deployment: quickstart/staged app settings, core answers schema and examples (80 / 30); answers reject a window shorter than the schedule interval.

## 2026-10-23 - DR routing, admin 3.3.0 and prerequisites, proven live

- Per-project optional backend failover (ADR 0034): routing contract, sync/resolver
  `routeBackendId`, gateway validation and forwarding, admin Backends page with optional circuit
  breaker, project failover section, `routing/pending` and `routing/{id}/publication`.
- `infra/dr/Publish-ProjectRouting.ps1` publishes project pools; `infra/dr/Invoke-DrPrerequisites.ps1`
  runs P0 discover, P1/P2 bootstrap (secondary VNet, DNS links, peering, identity shells) and verify.
- Gateway policy deployed as per-section policy fragments: Standard v2 began refusing API policy
  documents over 16 KiB (documented limit 512 KiB).
- Live: Contoso and Fabrikam lab P0-P2 in Central US; Fabrikam lab Stages 5 and 7; SASLAB1 failover drill with
  restore and switch-off; test quotas restored. Third subscription still HTTP 403.
  Evidence: [DR implementation](design/DR-IMPLEMENTATION.md#implemented-and-proven-2026-10-23).

## 2026-10-23 - DR implementation branch and prerequisite contract

- Started the DR work from the single-region Admin 3.2.0 state (now `feat/admin-console-v2`). DR-01 defines prerequisite-first
  identity/network preparation and a staged rollout in [DR implementation](design/DR-IMPLEMENTATION.md).
- [ADR 0034](adr/0034-dr-project-routing-and-prerequisites.md) replaces unconditional pools with
  project-specific optional failover, off by default. Backend registration does not authorize project
  routing; compatible fallback selection, isolated breaker scope, verified publication and audit are
  required. No admin/gateway behaviour changes are implemented in this packet.
- Read-only ARM discovery: Fabrikam lab and Contoso visible; the supplied third subscription and its exact
  APIM/Foundry targets return HTTP 403. Identifiers/evidence stay in session-private inventory files.
  No deployment, inference-spend test, consent or resource mutation was performed.
- Existing stages 0-8 are not renumbered. Runtime backend administration, pool publication, accounting
  continuity, data replication, edge deployment and failover drills remain separate roadmap packets.

## 2026-10-23 — DR diagram: original Azure icons and network boundaries

- Preserves the left-to-right layout with active/passive application regions in the middle and
  managed Foundry, Log Analytics and Cosmos services on the right.
- Uses original Microsoft Azure SVG icons, embedded for offline viewing. Front Door, WAF and subnet
  icons were added from the same Microsoft V24 collection; provenance and hashes are recorded.
- Regional VNets show separate APIM/Functions outbound-integration subnets and private-endpoint
  subnets. Cosmos and Log Analytics stay outside VNet boundaries. Monitor private endpoints connect
  to a shared AMPLS for private queries; APIM diagnostic ingestion uses the managed Microsoft channel.
- Reproducible vector/PNG generator: `docs/diagrams/dr-network-architecture.py`.
  Design only; no Azure deployment changes.

## 2026-10-23 — DR diagram: Standard v2 and Foundry backend resilience

- Updated the proposed DR diagram and ADR 0033 to use two Standard v2 APIM instances, private
  inbound through Front Door Premium (WAF and built-in DDoS protection), with outbound VNet
  integration rather than Standard v2 VNet injection.
- Added multiple illustrative Foundry members, model-specific local/remote priority pools and
  per-member circuit breakers. Documented cooldown, exhausted-pool failures, independent gateway
  breaker state, shared quota and no replay of partially delivered streams.
- The design requires private remote routing, identity grants and actual-backend accounting.
  Updated the PNG and browser HTML. No infrastructure or application behaviour changed.

## 2026-10-23 — Disaster recovery design (active/passive)

- [DR-ACTIVE-PASSIVE.md](DR-ACTIVE-PASSIVE.md) and [ADR 0033](adr/0033-dr-active-passive.md):
  - East US 2 active, Central US passive.
  - Front Door Premium with WAF.
  - Two APIM Premium v2 instances.
  - Cosmos with one write region and one read region, Session consistency.
  - One Log Analytics workspace replicated to Central US.
  - Fail-closed budgets with a ledger continuity gate before the reconciler restarts.
- East US + West Central US was rejected: neither region offers APIM Premium v2, and West Central US
  is not a Log Analytics replica location.
- Diagram: `docs/diagrams/dr-active-passive.mmd`, rendered to `docs/images/dr/dr-active-passive.png`.
  Design only; nothing deployed.

## 2026-10-23 — Developer self-service usage (`/usage`)

- Resolver route `POST /api/me/usage` (`src/resolver/my-usage.ts`), gateway API `ccof-usage`
  (`GET /me/usage`, policy `infra/gateway/policy/my-usage.template.xml`), client `ccof-usage` and the
  Claude Code `usage` skill. No new Azure resource, Entra app or permission. Staged Stage 5 deploys the
  API; Stage 7 the resolver. See [USAGE-SELF-SERVICE.md](USAGE-SELF-SERVICE.md).
- Tests: resolver 4, gateway render 4, client 3; 7/7 mutants caught.
- Live on Fabrikam lab: $10.09 of real calls; `/usage`, the admin reconciler snapshot, admin chargeback and the
  load script's own total all equal 1,008.7586 CCU. Fabrikam lab reconciler timer is now enabled
  (`reconciler.timerEnabled: true`).

## 2026-10-23 — Developers CSV includes user names

- Chargeback > Developers > Export CSV adds `displayName`, `userPrincipalName` and `nameLookup` after
  the `person` object ID (`admin/ui-v3/lib/user-names.ts` `withUserNames`). The object ID stays the
  accounting key. Names come from the same in-memory Graph lookup as the tables, so they need
  `ADMIN_USER_NAMES_ENABLED=true` and `User.Read.All`; otherwise the columns are empty and `nameLookup`
  states why (`disabled`, `permission_required`, `not_found`, `unavailable`).
- The UPN is the sign-in name; it can differ from the Entra `mail` attribute, which is not read.
- Tests: `admin/tests/csv-user-names.test.ts` (2; a mutant dropping the UPN fails); admin 116 pass; demo
  export checked in Edge (224 rows, all resolved).

## 2026-10-22 — Deployment, admin operations and user onboarding guides

- Added [deployment runbook](runbooks/DEPLOYMENT-RUNBOOK.md): Entra app/group/managed-identity
  configuration tables, required Graph grants, resource/access-team JSON handoff, network/endpoint/DNS
  prerequisites, stages 0-8, Portal screenshots, recovery and acceptance.
- The one-hour execution target explicitly assumes resources, approvals and network readiness;
  the current templates do not import arbitrary precreated managed identities or provide a
  read-only Stage 4. No unmeasured greenfield one-hour guarantee is claimed.
- Added [admin operations](runbooks/ADMIN-OPERATIONS.md): project/group onboarding, token and money
  budgets, retirement, removal limits, audit, and Portal/APIM/registry steps for another Foundry backend.
- Added [user onboarding](runbooks/USER-ONBOARDING.md): `onboarding.json` versus `config.json`,
  self-service sign-in/setup, user-context Intune packaging and detection examples, rollback,
  and the distinction between file detection, user sign-in and actual gateway acceptance.
- Reused labeled historical Portal references and added three synthetic 3.2 console screenshots.
  Intune tenant rollout and universal Desktop packaging remain explicitly unverified.
- Final Contoso Stage 8 rerun passed its configured negative/authentication matrix; no model call
  was admitted because the sandbox remains Marketplace-blocked. This is not positive inference proof.

## 2026-10-22 — Admin 3.2.0 bug bash (live in Contoso)

- Sync: memberships of retired projects no longer count in the removal-fraction base, which had made the
  limit easier to pass for other projects' removals (`src/sync/plan.ts`, regression test in `tests/sync-plan.test.ts`).
- Change record: a write that raised an error is recorded as `unconfirmed` (it may have been applied),
  not `failed`.
- Removal limits: an expired override can be switched off; the console no longer offers to keep an
  expired expiry.
- Stage 4 preauthorizes `admin.extraAllowedClientIds` (for example Azure CLI) on the admin app and reads it
  back; before, those clients hit AADSTS65001 although `ADMIN_ALLOWED_CLIENT_IDS` accepted them.
- Live (Contoso, Stages 3/4/5/7 reapplied): 26 API and security checks pass (401 for missing, forged,
  tampered and ARM tokens; no foreign CORS origin; 413/422/412/428 on bad limit writes; 400 on query
  injection attempts). The sync read the admin override (`removal_limits_from_admin`, 7 / 0.25). Retiring
  test project CONLAB3 removed its membership at the next run without reading its group. The change
  record lists each step. Independent security review: no findings.

## 2026-10-22 — Admin 3.2.0: project retirement, removal limits, change record

- **Retire project** (V3 project Settings, `POST /api/projects/{id}/retire`, If-Match and the project ID
  repeated in the body). Sets `status: "retired"` and `retiredAt`; edits then return 409
  `project_retired`. The sync removes all memberships of a retired project at its next run without
  reading its groups, outside the removal limits (`src/sync/plan.ts`, `src/sync/run.ts`). Other
  non-active statuses still freeze the project.
- **Removal limits** page and `GET/PUT /api/v3/sync/removal-limits`: an override of
  `SYNC_MAX_REMOVALS_PER_RUN` / `SYNC_MAX_REMOVAL_FRACTION` with reason and expiry (≤ 90 days), stored
  in `adminConfig`. The sync reads it when `SYNC_LIMITS_CONTAINER` is set; a missing, invalid, expired
  or unreadable override falls back to the app settings (`src/sync/removal-limits.ts`).
- **Change record**: every admin change (projects, catalog, removal limits) is written to `adminConfig`
  before it is applied and completed with its result; if it cannot be written, the change is refused
  with 503 `change_log_unavailable` (`admin/src/change-log.ts`). Audit has a Change record / Telemetry
  source switch; project Activity reads the change record. `GET /api/v3/audit/changes`.
- Staged deployment: Stage 3 assignment `sync-limits-reader` (Cosmos Built-in Data Reader on
  `adminConfig`, only with the admin app); Stage 5 sets `SYNC_LIMITS_CONTAINER=adminConfig` with the
  admin app. `tests/Test-StagedStages.ps1` checks both.
- [VDI upgrade](ADMIN-V3-VDI-UPGRADE.md) section 9: admin and sync packages, the sync grant and setting.
- Tests: admin 114, sync 237 (1 skipped), staged 355 checks; 11/11 mutants caught (control load
  failure reported separately); Edge check of retire, removal limits, audit in both themes and as reader.

## 2026-10-22 — Admin 3.1.0: Entra names and admin-only VDI upgrade

- V3 displays current Entra display names/UPNs beside full object IDs in Overview, Chargeback
  Developers, Budgets/Reconciler and Audit/Project Activity. Accounting, CSVs and filters keep IDs.
- Authenticated, bounded Graph lookup using the admin managed identity, enabled with
  `ADMIN_USER_NAMES_ENABLED=true` and Graph application `User.Read.All` with tenant admin consent.
  Missing users, denied permissions and provider failures keep IDs and other data available.
- Names are memory-only. Browser cache uses remaining server freshness, translated for clock
  skew, instead of restarting a five-minute TTL. Server lookup (including token acquisition) and
  browser queue have deadlines; failing batches cancel sibling requests.
- Added [manual VDI upgrade](ADMIN-V3-VDI-UPGRADE.md): existing managed identity consent, SPA
  redirect, private publishing, settings, verification and rollback. No changes to the gateway,
  sync, reconciler, APIM policies or deployed permissions.
- 108 admin tests, build/package, Edge UI/failure checks and the repository packet gate pass.

## 2026-10-21 — Network is the last setup stage

- New stage order: 0 checks, 1 resources, 2 schema, 3 grants, 4 Entra, 5 configuration,
  **6 network**, 7 code and data, 8 acceptance. As in the manual deployment, the customer usually
  builds the network; stages 2-5 do not need it, and Stage 7 requires it.
- `network.mode: verify` is the default: Stage 6 changes nothing and runs
  `scripts/manual/Test-NetworkConfiguration.ps1` (read-only) against the Stage 1 resources; a FAIL
  row stops it. `existing` and `create` (lab) remain opt-in.
- Templates and ARM deployment names follow the numbers: `stage2-schema`, `stage3-grants`,
  `stage5-config` (+ `stage5-api-telemetry`), `stage6-network`. An existing `state.json` moves to
  the new keys on first read (backup `state.layout1.json`).
- Fixes found on the way: the network check never reached Azure (`& az` recursed into its own
  `Az` function), failed on unrelated same-named DNS zones, and changed the CLI default
  subscription (`az account set`); the schema stage could not be rerun after grants; Stage 7 could
  not be rerun after a successful snapshot ([B-16 to B-20](../BUGS-FOUND.md)).
- Portal walkthrough steps and screenshots renumbered to match.

## 2026-10-21 — Portal walkthrough on both Standard v2 deployments

- Playwright walked the guide's 20 Portal steps on the signed-in Fabrikam lab and Contoso Portals:
  20/20 and 19/20 pass; the remaining Contoso step is the APIs blade staying on "Service is getting
  ready..." while ARM lists the API ([report](STAGED-STDV2-RUNS-2026-10-20.md#portal-walkthrough-with-playwright)).
- Walker fixes in `tests/playwright`: blade-menu navigation for sub-blades without a stable deep
  link, IAM **Role assignments** tab and list filters, reuse of the signed-in tab and its Portal
  host, one re-read for slow blades, literal-string masking. Two weak expectations were tightened;
  a negative control shows the resolver Authentication check fails on the wrong blade.
- The staged guide embeds 13 masked Contoso captures (`docs/runbooks/images/staged-portal`).
  Pages that list people are not published.

## 2026-10-20 — Staged deployment bug bash and live recheck

- Stage 1 shared-RG ownership now uses exact prior deployment resource IDs; the inventory verifier
  ignores unrelated and later-stage resources.
- Stage 2 create-mode retries skip the authoritative network deployment when a VNet already exists
  with saved state, and refuse to rewrite an existing VNet when that state is missing. DNS-link
  checks support earlier deployment outputs.
- Stage 8 acceptance uses the configured project header. Dependency hashes now migrate only when
  saved outputs match exactly or the relevant ARM outputs confirm the stable projection.
- Logged findings B-10 through B-15 in [`BUGS-FOUND.md`](../BUGS-FOUND.md). Offline staged,
  customer-deployment, quickstart and public-manual checks pass. Stage 1, Stage 2 and Stage 8
  acceptance rechecks and the Stage 4 grant recheck pass in both Fabrikam lab and Contoso
  ([report](STAGED-STDV2-RUNS-2026-10-20.md)).

## 2026-10-20 — Standard v2 and private Foundry, Fabrikam lab and Contoso

- Stage 1 can create a keyless private Foundry account with Claude deployments
  (`foundry-account.bicep`; `modelProviderData` required, API `2025-10-01-preview`).
- Stage 2 integrates a Standard v2 APIM with the VNet (outbound) and creates the Foundry private
  endpoint with its three DNS zones.
- `sharedResourceGroup` and the guarded Stage 1 rerun: what-if must not change resources outside
  the deployment's prefix. State is bound to tenant/subscription/RG. Stage 8 correlates telemetry by
  this run's request IDs.
- Live: Fabrikam lab (shared RG) stages 0-8 with 200 responses; Contoso stages 0-8 with new
  Entra objects, Claude blocked by the sandbox subscription, Graph consent refused without an active
  admin role ([report](STAGED-STDV2-RUNS-2026-10-20.md)).

## 2026-10-20 — Manual Portal walkthrough and verification gaps

- Added click paths for the staged guide, Foundry setup prerequisites, Standard v2 outbound
  networking, IAM and Entra checks, and the operations that still need Bicep or CLI.
- Embedded five existing masked Portal screenshots beside the relevant steps. They are
  labelled historical navigation references, not new Fabrikam/Contoso deployment evidence.
- Real Playwright Portal probes for Fabrikam and Contoso reached the Microsoft sign-in page.
  Fresh blade captures and the requested Standard v2 runs remain blocked on sign-in and
  confirmation of the separate Fabrikam lab/personal subscription targets.
- Documented unresolved APIM integration, Foundry provisioning, cross-target state reuse
  (reproduced offline) and uncorrelated telemetry acceptance. Bicep compilation and existing
  stage tests pass but do not prove those missing behaviours.
- Playwright verified the rendered guide's five images and internal anchor. A broken-image
  negative control failed as intended, and restoring the image passed.

## 2026-10-20 — Stages 2-8 implemented and run live

- New entry points in `infra/staged`: `stage2-network.bicep`, `stage3-schema.bicep`,
  `stage4-grants.bicep`, `stage6-config.bicep` (+ `stage6-api-telemetry.bicep`), and the driver
  `Invoke-StagedDeployment.ps1` (stages 0-8: preview by default, apply, read-back, state).
  Configuration: `staged.config.example.json`.
- Stage 1: optional APIM moved into `apim-service.bicep` (what-if failed on the conditional scope);
  `BasicV2` allowed; outputs `names` and `apimName` for later stages.
- Live run in a new lab RG after deleting the Stage 1 RG: all nine stages verified, gateway
  401/200/403 matrix, Admin V3 with live chargeback data
  ([report](STAGED-LIVE-RUN-2026-10-20.md), 20 screenshots in `docs/images/staged`).
- Tests: `tests/Test-StagedStages.ps1` (stage boundaries with a negative control, Cosmos
  contract against the quickstart, driver and configuration checks).
- Runbook rewritten: [configurable staged deployment](runbooks/STAGED-DEPLOYMENT-V2.md).

## 2026-10-20 — Stage 1 resources-only proof

- Completed live provider verification of the existing staged templates in an
  isolated new lab RG: 20 template resources at read-back (Application Insights
  later auto-added four Failure Anomalies alert rules, recorded in the report);
  all four private/keyless service checks pass, and no schema, application settings or runtime grants were created.
  Existing inference/admin deployments were not write targets. APIM is deferred.
- Added a scoped work ledger and local Ironclad charter/gate without installing
  hooks or changing CI. The stage contract remains the existing resources-only
  template and recursive offline test.
- Added the Stage 1 [live report](STAGE1-LIVE-VERIFICATION.md) and
  [permission/configuration/runbook](runbooks/STAGED-DEPLOYMENT-V2.md).
- Full packet gate, root regression/type-check/build and 95 admin tests pass.
  Later-stage entry points, Admin V3 Azure acceptance and scale/accessibility
  verification remain pending.
# Change log

## Unreleased - One-command code update (feat/single-update)

- feat(update): `infra/update/Build-CcofRelease.ps1` builds every app package (resolver, sync, reconciler with
  the configuration's rate card, admin) from the current commit into `.ccof-releases/<version>/` with
  `manifest.json` (commit, Node version, SHA-256 and size per zip). It refuses a dirty tree and never deploys.
- feat(update): `infra/update/Update-Ccof.ps1` deploys a release to every Function App in the stage state and
  the DR state. It is preview by default. Per app it runs OneDeploy, trigger sync and a readback (deployment
  record, host Running, functions listed). It proves app settings unchanged (hash comparison; values never
  printed) and region B timer fences kept.
  - `-Access Public` deploys directly. `-Access Private` deploys through the private endpoint from inside the VNet.
  - `-TemporaryPublicAccess` is an opt-in fallback: caller IP only, exact original restored in `finally` and
    read back, exit 3 on mismatch.
  - `-Rollback` redeploys the previous release from `history.json`.
  - All apps are checked before the first change.
  - See [UPDATE.md](runbooks/UPDATE.md) and [ADR 0043](adr/0043-one-command-code-update.md).
- feat(cicd): opt-in `update_only` (GitHub Actions) and `updateOnly` (Azure DevOps) runs: build, preview, then
  apply after the `<env>-gate-update` or `ccof-<env>-update` approval. Default runs are unchanged
  (compile-time insertion in Azure DevOps; GitHub skips the stage jobs only when `update_only` is set).
- docs: older multi-step update pages are marked superseded and link to UPDATE.md; nothing was deleted.
- test: `tests/Test-CcofUpdate.ps1` (offline, stubbed az) covers discovery, preview without mutation, restore
  in `finally` after a failed deploy, rollback and dirty-tree refusal. `tests/Test-CicdTemplates.ps1` now also
  asserts the default runs are unchanged and the update is gated.

## Unreleased - CI/CD with Entra grants last (entra.deferGrants)

- feat(staged): `entra.deferGrants: true` lets a CI/CD identity with no Microsoft Graph permission run
  Stages 0-7 and DR. Stage 0 skips `/me` and the group reads. Stage 4 records the existing IDs with
  `verification: deferred`. Stage 5 workbook and Stage 7 (sync timer, no delegated snapshot) need no
  Graph call, and DR admin redirects are handed over. The configuration is refused without existing
  application IDs, with `sync.mode: delegated-snapshot`, with group members, or with `@me` editors.
- feat(staged): `infra/staged/Invoke-EntraFinalize.ps1` writes the exact Entra admin commands from the
  recorded state (Markdown and JSON). These cover enterprise applications, assignment required, admin
  roles, sync Graph application permissions (including region B), admin redirects and groups. With
  `-Validate` it checks them through read-only Graph and writes `entra-finalize.json`. See
  [CICD-ENTRA-LAST.md](CICD-ENTRA-LAST.md).
- feat(staged): `infra/staged/Invoke-StagedPipeline.ps1` runs the pending stages in order and skips
  each stage whose record is still valid (same configuration and dependency hashes). It pushes
  `state.json` to a blob container (`-StateUrl`, Entra ID auth) after every stage, including a failed
  one, so the next pipeline run resumes where the last one stopped. A changed stage reruns along with
  its dependents.
- feat(staged): TLS 1.3 for production, set in configuration (defaults unchanged). stage1.minTlsVersion: '1.3'
  sets siteConfig.minTlsVersion on every Function App, in region A and in DR region B.
  stage1.apimBackendTls13: true sets the APIM gateway custom property
  Microsoft.WindowsAzure.ApiManagement.Gateway.Security.Backend.Protocols.Tls13. That key is not
  in the 2024-05-01 REST reference, so treat it as unverified. Client-side TLS 1.3 is already on for every
  APIM tier and for Front Door. Front Door's minimum TLS policy applies only to custom domains, which the
  DR profile does not use. Stage 1 is create-only, so set these before the first deployment.
- feat(cicd): .github/workflows/deploy.yml (OIDC with environments as approval gates) and
  pipelines/azure-pipelines.yml (workload identity federation with ManualValidation@1) run Stages
  0-7 and DR region B. Every job resumes from the blob state. They end with the manual Entra steps
  artifact and a post-grant validation job. Private endpoints need a self-hosted runner or agent
  inside the VNet. Invoke-StagedPipeline.ps1 -SyncOnly pull|push moves the DR standby state as well.
- fix(staged): `Invoke-EntraFinalize.ps1 -Validate` looks up service principals with `$filter=appId eq '<id>'`. The `servicePrincipals(appId='<id>')` form was refused by the Azure CLI argument guard, which rejects parentheses, so every enterprise application showed as missing. Found in the infysim lab.

## Unreleased - Stage 3 routing grant readback

- test(self-service): `scripts/manual/Invoke-SelfServiceAcceptance.ps1` collects the two-region
  acceptance facts (workers, admin flags, routing grants, capabilities, and with `-Phase Apply` one
  Apply job, its replay, the standby read and the worker run lines); `SelfServiceAcceptance.psm1`
  returns the verdicts. `tests/Test-SelfServiceAcceptance.ps1` breaks each check once and expects only
  that check to fail. Runbook: ADMIN-SELF-SERVICE.md, "Two-region acceptance (SS-03)".

- fix(admin-ui): the Onboard Foundry account form lists the allowed accounts by name as buttons that fill
  the resource ID, and discovery scopes by resource group or subscription. It no longer prints every
  `ADMIN_RESOURCE_IDS` entry (APIM and Function App IDs included) as one unwrapped line over the next field.

- fix(staged): `admin-routing-grant.bicep` now outputs the subscription-scoped role definition ID
  (`/subscriptions/<id>/providers/Microsoft.Authorization/roleDefinitions/<guid>`), which is the form ARM
  returns for role assignments. The resource-group form from `role.id` made the Stage 3 `-Apply` readback
  fail with `expected one optional admin routing grant ... found 0` although the grant existed
  (Infosys STG, 2026-12-11). The assignment itself is unchanged.

## Unreleased - Positive Apply verified live (single region); Stage 5 syncs worker triggers

- fix(staged): Stage 5 `-Apply` now posts `syncfunctiontriggers` for the reconciler and the sync app before
  its settings read-back, and records `verify.triggerSync`. The `applyControl` timer is registered only when
  `CCOF_APPLY_WORKER_ENABLED=true`, and Flex Consumption had not scheduled it on the Contoso reconciler, so
  Apply stayed `worker_fence_unverified`.
- Live (Contoso lab cnov25, 2026-11-21): Apply job `8ffa6bd4...` succeeded with real `runSync` (run
  `3c59c393-c1b8-4249-882c-46ac48427b7b`) and `runReconciler` (run `44198891-7b59-4590-a61b-91fbdcdd1756`)
  receipts from the `applyControl` functions. Code was deployed through a private runner VM with
  Update-AdminFromVm. The two-region positive Apply is not yet run (SS-03).

## Unreleased - Apply now works on a single-region deployment

- fix(apply): the worker heartbeat, the active-pair proof and the admin capability refused fewer than two
  worker pairs, although Stage 5 accepts one. A single-region deployment with `admin.applyNow:true` therefore
  never wrote a heartbeat and reported `worker_targets_invalid` permanently. One approved pair is now accepted;
  the ADR 0041 rule is unchanged (exactly one enabled pair, every other pair fenced). See
  [ADR 0042](adr/0042-apply-single-region-worker-pair.md).

## Unreleased - Worker upgrade and Apply negative verified live

- The worker ZIPs rebuilt on the updater VM at `3b45d66` (SS-13 fix) upgraded all four lab workers through
  the private runner. Each host started, and the readback reported the expected package SHA-256 (Sync
  `e4fb18c2...`, Reconciler `5fcd37a3...`). The six-app preservation audit passed afterwards. SS-13 resolved.
- Apply negative: with `ADMIN_APPLY_ENABLED=true` and `ADMIN_WORKER_RESOURCE_IDS` on admin A and no enrolled
  workers, Apply reported `unavailable` / `worker_fence_unverified`; an Apply POST returned 409
  `feature_unavailable` and created no job; routing and history stayed available. The settings were then removed
  and read back equal to the pre-test collection.

## Unreleased - Packaging: worker ZIPs no longer depend on the build machine's umask

- fix(packaging): `New-CoreZip` writes every ZIP entry with mode 0644 and includes dot files
  (`node_modules/.bin`, `node_modules/.package-lock.json`). A worker ZIP built on Linux under
  `umask 077` had 0600 entries and no dot files, and the Flex host recycled after deployment
  (SS-13). Packages built on Windows and Linux now have the same file list and modes.

## Unreleased - Private runner: worker upgrades no longer roll back on the CLI start-up health message

- fix(runner): on Flex with managed-identity AzureWebJobsStorage, `config-zip` can report
  `Deployment was successful but the app appears to be unhealthy` or `Failed to fetch host key to
  check for function app status` after a successful deployment and exit non-zero (azure-cli
  `check_flex_app_after_deployment`; azure-functions-host #11782, #11636). For Sync and Reconciler
  packages, `admin-update.sh` now records the message and decides by the polled readback (functions,
  host, guard), which still rolls back on a real failure. Admin packages are unchanged. Resolves SS-08.
## Unreleased - Routing permission isolation verified live

- Removing the CCOF APIM Backend Writer assignment from admin A's identity on the standby APIM moved
  `publish-routing` to `permission_required` after about 2.5 minutes. The capability named
  `backends/read` and `backends/write` on that APIM. A publish POST returned 403
  `feature_unavailable`. Project, registry and history reads still returned 200, and Apply kept its
  existing state. Restoring the same assignment made routing available again after about
  1.5 minutes.
- Lab acceptance script defect: the post-run clean-up deleted the active pool and its members,
  which `failover.active` still referenced (state `disabled_with_pool`). The six backends were
  recreated from the run evidence. The clean-up now keeps the pool named by `failover.active` and
  its members. This affected only the session acceptance script, not product code.
- SS-12 review: Coder, QA and Security PASS (`aa0036d..0330179`).

## Unreleased - Routing publication verifies ARM read-back of unset properties

- The first live `publish-routing` job failed `verification/routing_readback_mismatch` after creating
  the member and pool backends in the first APIM. ARM GET returns unset backend properties as
  `null`: `title` on every backend, `protocol` and `url` on a pool. The read-back comparison only
  ignored `null` on `credentials`, `resourceId` and `circuitBreaker`. It now ignores a `null`
  property on any key; a `null` where a value is expected (for example `protocol`) still fails.
  New test in `admin/tests/self-service-routing.test.ts` failed before the change (SS-12).
- The lab WAF override from SS-11 took about 16 minutes to take effect after the PUT returned
  Succeeded.

## Unreleased - Front Door WAF lets the console register a backend

- Live routing acceptance found that registering a fallback backend returns Front Door's HTML 403.
  WAF logs show DRS 2.1 rule 931130 (remote file inclusion, off-domain link) matching JSON field
  `url` with score 5, which reaches the blocking threshold in Prevention mode, for scripts and
  browsers alike. `infra/dr/frontdoor.bicep` now overrides only rule 931130 to skip only the JSON
  body field `url`; every other rule still inspects it. Because the policy covers the whole
  endpoint, a gateway request body key named `url` is also exempt from 931130 only.
  `tests/Test-DrStandby.ps1` fails without the override and passes with it (122/122).
- SS-09 is confirmed fixed live: both lab admins run `0cc43c3` and report `publish-routing` and
  `history` available.

## Unreleased - Cosmos operation storage and live lab acceptance

- Corrected the job-store assumption that missing Cosmos point reads throw. The installed SDK
  returns a 404 response with no resource; both the initial probe and first project/registry lease
  now reach their existing create-on-miss branches. A faithful SDK fixture reproduces both failures;
  23 focused checks, 260 admin tests, admin typecheck and a valid guard mutation pass.
  Conflicting probe records, denied permissions and conditional lease writes retain their behavior.
  Five scoped council verdicts pass, including independent Security with no vulnerabilities.
  Full diagnostic tests pass in 932.6s, but packet gates 7 and 8 exceed the unchanged 900s
  test limit; typecheck/build pass. The correction remains uncommitted and undeployed.
  Runtime investigation is SS-10; no test, command or timeout is weakened.
- `npm test` runs the PowerShell suites in parallel, each with its own TEMP, printing output per
  suite in name order and failing when any suite fails (SS-10). The full packet gate passes in 273s
  instead of timing out at 900s; `tests/Test-RunTestsRunner.ps1` covers parallelism, isolation,
  order and failure exit codes, and catches both mutations tried.
- Both lab admins were privately upgraded at `e39482c`, with guard equality and retained ZIPs.
  Routing/history opt-in preserves all other settings. Live history capture, preview and restore,
  authentication/ETag/input negatives and existing-project/inference baselines pass.
  Routing acceptance remains failed pending a real retry after the storage correction.
- First standby sync upgrade fails platform health and automatically rolls back to its exact
  approved previous package; other workers remain untouched. Host telemetry identifies
  `AzureWebJobsStorage` client creation as the unhealthy component, with code indexed successfully.
  Matching storage identities/Blob Data Owner and current VM-origin private DNS/HTTPS checks do
  not recover the original host client-construction exception or establish a fix.
  The updater VM is restored to deallocated and read back. No Entra, authentication, public-access or writer-fence change;
  no new optional APIM/Cosmos grant. Customer rollout and CI/CD remain deferred.

## Unreleased - Private updater authentication guard read

- Corrected `authsettingsV2/list` from POST to the documented GET. A live read-only probe
  under the updater identity confirms the method mismatch; the safe upgrade stopped before
  build/deployment and no permissions were added. The offline stub now rejects POST and a
  method-specific assertion covers the read; 85 updater checks pass after the reproduced RED.
  Settings/auth/access hashing and fail-closed behavior are retained. The next full gate and
  private upgrade retry passed at `e39482c`: full gate exits 0, A admin guardReadback true,
  both existing project reads retain HTTP 200/original ETags, optional capabilities disabled.
  B admin also passes; worker deployment and complete opted-in acceptance remain pending as described
  above. Upgrade examples use absolute evidence paths.

## Unreleased - admin updater content-addressed rollback

- `Update-AdminFromVm.ps1 -PreviousSource Recovered`: safe upgrade and rollback can use the platform-active
  archive identified only by SHA-256 when its source commit is unknown; commit labels are refused (SS-06).

## Implemented, not released - Admin self-service operations (ADR 0041)

- Added independently optional console routing publication, guarded Apply now and immutable
  configuration history/preview/restore. Capability-local denials identify the required action
  and scope; missing optional access does not bypass mandatory authentication or audit.
- Routing verifies every approved gateway before ETag-guarded activation. Apply uses durable
  Cosmos requests and correlated worker receipts without enabling standby timers; transient
  receipt reads retry without redispatching completed sync. Restore validates current state
  without rewinding identity, retirement, spend, counters or audit.
- Added default-off staged/DR settings and scoped optional grants. Extended the existing private
  updater to explicit admin/sync/reconciler targets, approved immutable sources and verified
  retained-artifact rollback, without writing existing app settings or public-access controls.
  No new Entra app roles or Graph writes are required; existing sync Graph reads remain separate.
- Five-role council passes or passes with notes; admin 259, root Apply 20 and 12 synthetic-API
  browser scenarios pass. Diagram drift is fixed and recovered active ZIPs supply exact-byte
  rollback without claiming source provenance. Full diagnostic output identifies the fourth
  gate's deterministic failure: an offline Apply test imports the SDK-wired adapter. Extracted
  its controller into an SDK-free module without weakening the live-Azure detector; 37 focused
  checks, mutation control, typecheck/build and scoped reviews pass. The diagnostic updater
  suite passes 84 checks. The full packet gate at `474ec8a` exits 0 (23 pass, 1 skip, 2 warn);
  `npm test` passes in 884.3 seconds, typecheck/build pass. Positive Graph
  Apply acceptance also lacks the lab's existing Graph read grants. Lab admin deployment and focused
  history acceptance are recorded above; no customer rollout. CI/CD work is deferred.
  See STATUS and UNKNOWNS SS-03 to SS-09.

## 2026-11-19 - Make diagram export hashes platform-stable

- Windows text-mode writes produced CRLF in generated exports while checked-in assets used LF,
  causing raw SHA-256 manifest drift with no change to the diagram content. Both generators now
  write LF; `.gitattributes` preserves LF checkouts, and the asset test guards against CRLF.
- Both documented `--png` generators, `python tests/test_architecture_assets.py` and
  `git diff --check` pass. The full packet gate at `474ec8a` exits 0 after the separate offline
  Apply SDK-boundary correction described above. Diagram fix merged as `2941fc4`.

## 2026-11-08 - Admin console onboards a Foundry account (ADR 0040)

- Backends > **Onboard Foundry account** (off by default, `admin.backendOnboarding`) checks an existing
  account read-only (scope, deployments, approved private endpoint, APIM roles, ID free) and then adds
  the APIM backend in every region, the gateway descriptor and the registry entry. No scripts and no
  Entra change; idempotent reruns. Roles and config keys: ADMIN-OPERATIONS section 7.
- Onboard rereads each record before writing: an APIM backend, registry entry or descriptor claimed
  for another endpoint or token audience since Check returns `409 backend_id_conflict`, and an APIM
  backend that does not read back with the account URL returns `502 onboarding_incomplete`. A rerun
  with nothing to change is audited as `unchanged`. ARM list reads follow `nextLink` on
  `management.azure.com` only.
- The wizard locks its fields while a request runs; the Backends page shows why onboarding is
  unavailable when the capability check fails with anything other than 404.
- Security review fixes: an atomic create-only reservation (`onboarding-claim` document in the
  backend's partition) so two concurrent onboards cannot claim one ID for different endpoints; an
  APIM pool backend is a conflict and is never overwritten; `ccof-` and `onboarding-claim` are
  refused in any letter case; a rerun with a different descriptor returns `changed:false` with
  `differences`; missing settings return `503 onboarding_misconfigured`; an APIM `403` names the
  failed step and the missing action. ADMIN-OPERATIONS section 7 lists the refusals and how to
  release a reservation.

## 2026-11-07 - DR Network checks the standby APIM SKU before changing anything

- Network preview and apply stop with `apim_sku_unsupported` before any what-if or write when the
  standby APIM is not StandardV2 (or PremiumV2), instead of failing midway with
  `ManagingVirtualNetworkConfigurationNotSupported` after endpoints were created.
## 2026-11-07 - DR Code no longer leaves build staging in the saved state

- After a successful Code phase the standby driver removes `.dr-state/generated/packages` (npm
  trees and per-app zips); package digests stay in `standby.state.json`. Saved archives shrink from
  about 82 MB / 41.7k files and save/restore no longer takes minutes.
## 2026-11-07 - DR Front Door cleanup error no longer hides the phase failure

- If clearing Front Door verification after a standby phase fails (lock, invalid JSON, write error),
  the original phase error is kept and the cleanup error is appended as
  `frontdoor_state_cleanup_failed`; the run still exits nonzero.
## 2026-11-07 - DR Cosmos offer name from real Azure

- Data preview and apply accept real Cosmos throughput offers, whose `name` is an internal ID (for
  example `ieLG`) rather than `default`. The offer is checked by its ARM ID and `type`; wrong parent,
  wrong or missing type still fail closed with `cosmos_throughput_invalid`.
- Tests now use sanitized real `az` captures (`tests/fixtures/dr-cosmos-cli`) instead of assumed shapes.
## 2026-11-06 - DR customer-shape end-to-end regression

- New offline test `tests/Test-DrInfosysShape.ps1` with a synthetic customer-shaped fixture
  (`tests/fixtures/dr-customer-shape`) runs every standby phase from Data to Verify and checks: all
  primary stages load, the primary APIM comes from `apim.existing`, Network uses only the Cosmos and
  blob DNS zones, no Microsoft Graph or Cosmos throughput write, Code takes the public path, and prior
  Front Door verification is cleared. Each fixture shape trait is asserted so a regenerated fixture
  cannot silently lose it.
## 2026-11-06 - DR Bootstrap preview what-if count

- Existing-network Bootstrap preview no longer fails after printing the what-if with "The property
  'Count' cannot be found on this object" when no what-if change is foreign (lab: only new identity
  Creates). The foreign-change list is now always an array, so one foreign change is reported as
  `whatIf:changes_existing_1` and no longer as the number of its keys. DNS link evidence is also
  always an array. Offline tests cover what-if results with zero changes, one owned change and one
  foreign change.
- UNKNOWNS APIM-ZR-04 records why a one-unit Standard v2 standby APIM with `zoneRedundant: true`
  shows an empty `zones` property; no code change.
## 2026-11-06 - DR Network Foundry DNS scope

- Network checks Cosmos and blob zone links, but does not invent or read Foundry zones when it
  manages no Foundry endpoint. It also tolerates unused Foundry IDs from older deployment outputs.
  Both required Cosmos/blob IDs must be present and distinct. When a Foundry endpoint is managed,
  three distinct zone IDs and successful link reads remain required. This does not verify
  connectivity to an existing primary-region Foundry endpoint.
- An offline partial-apply retry fixture covers matching endpoints and already-integrated Functions
  and APIM; reconcile real resources and review a fresh preview before any approved retry.

## 2026-11-06 - DR Cosmos throughput and existing primary APIM

- Data previews database and dedicated-container offers, including mixed shared/dedicated throughput.
  It recognizes the documented missing-offer error and Azure-core multiline form only with verified
  resources and consistent diagnostics; unexpected errors stop. Throughput reductions and manual
  migrations require explicit approval, and serverless conversion requires a fresh preview.
- With a blank primary Stage 1 APIM ID, standby resolves a complete `apim.existing` reference using
  the staged driver's logic. It prints the resolved ID for review, rejects missing, invalid or
  conflicting references, and does not ask an operator to edit state.
- Offline actual-driver tests cover both fixes, negative cases and mutation checks. Live response
  behavior and the configured primary APIM still require owner verification.

## 2026-11-06 - DR existing-network and manual Entra safety

- Standby can select an existing VNet in a separate resource group. Bootstrap validates its
  network and DNS prerequisites, reuses existing identities and deploys only missing identities.
  Existing-network integration, private endpoint/DNS changes and initial public APIM creation
  require separate operator approvals; private Function Apps are not opened for publishing.
- Manual Stage 4 group metadata is used without a deployer Graph call. Private publishing checks
  each app's approved endpoint and SCM DNS/TCP path; this preflight is not end-to-end readiness.
- Standby apply and Verify attempts invalidate stale phase, dependent and Front Door verification
  records before Azure work; previews leave them intact. Network and public-ingress approvals apply
  in both network modes, and Shells refuses to reopen a private existing Function App. The standby
  template supports StandardV2 and refuses PremiumV2 before deployment.
- This is a standby-only release. The Front Door driver and its related runbook are not part of it:
  **all Front Door operations remain STOP**, including primary recovery, until a later safety release.
  The new readiness helper and state invalidation do not make the older Front Door driver safe.
- Offline tests and negative controls cover standby guards. Front Door driver integration cases are
  deferred to the follow-up release. No customer deployment or private publishing has been tested;
  see the [standby runbook](runbooks/DR-STANDBY-CLOUD-SHELL.md).

## 2026-10-30 - Health and outage e-mail alerts (add-on)

- New `infra/monitoring/Invoke-HealthAlerts.ps1` with `health-alerts.bicep`: an add-on applied after
  Step 8 (with or without Front Door) that e-mails an action group when a service stops answering or
  reports failures. It covers the admin Health page's signals: availability tests through Front Door
  or directly (APIM status, admin console, resolver 401), APIM 5xx, backend 5xx and capacity, gateway
  503 `entitlement_unavailable` rate, gateway telemetry silence, Function App 5xx and exceptions, sync
  run failures, reconciler run failures (for example `ledger_continuity_gap`) and staleness, Cosmos DB
  429, 5xx and availability, Foundry server errors and Front Door origin health and 5xx.
- Preview runs what-if; any Delete, or any Create or Modify of a resource that is not
  `<stem>-health-*` with the tag `ccof-component=health-alerts`, stops the run. `-TestNotification`
  sends a test e-mail; `-Remove` deletes only the owned resources. Azure Resource Manager only, no
  Microsoft Graph; Monitoring Contributor on the resource group. Runbook:
  `docs/runbooks/HEALTH-ALERTS.md`.
- `tests/Test-HealthAlerts.ps1`: 92 offline checks with a stub `az`; mutants of the what-if,
  probe, ownership, receiver and tag guards are caught.
## 2026-10-30 - Step 4 manual checklist names the enterprise applications

- With `entra.manualVerification`, the Step 4 checklist asks the Entra administrator to confirm a
  service principal (enterprise application) for the gateway and resolver (and admin) registrations.
  Without the resolver's, APIM's managed identity cannot get a resolver token and the gateway answers
  503 `entitlement_unavailable`; without the gateway's, user tokens fail.
- `tests/Test-StagedStages.ps1` 471 checks (1 new); its mutant is caught.

## 2026-10-29 - Step 8 gatewayUrl must end with apim.apiPath

- `acceptance.gatewayUrl` is refused unless it ends with `/<apim.apiPath>`. Case: a value missing the
  slash between host and path (`https://<host>.azurefd.netanthropic`) passed the earlier check and
  named a host that does not exist.
- `tests/Test-StagedStages.ps1` 470 checks (3 new); the path check's mutant is caught.

## 2026-10-29 - Front Door with an existing APIM in a region

- `infra/dr/Invoke-DrFrontDoor.ps1` works when a region uses an existing APIM. Stage 1 records
  `apimId` and `apimGatewayUrl` only when it creates the APIM, so for an existing APIM both were empty
  and the driver stopped with "Cannot bind argument to parameter 'PrimaryApimHost' (or
  'PrimaryApimId') because it is an empty string". The driver now takes the APIM resource ID from the
  staged config `apim.existing` (subscriptionId, resourceGroup, name), as stage 1 itself does, and
  reads the gateway URL from Azure Resource Manager. The same applies to region B. If the APIM or its
  gateway URL is still unknown, the driver stops with a message naming the region.
  Behaviour is unchanged when the state has both values.

## 2026-10-29 - Front Door in front of the primary region before region B exists

- `infra/dr/Invoke-DrFrontDoor.ps1 -PrimaryOnly` deploys, approves and verifies Front Door Premium with
  region A's APIM and admin origins only, so users can be given the permanent Front Door host before
  the DR standby region is built. Before: the driver stopped when region B's state was missing.
- Profile, endpoint, origin group, route, WAF and security policy names depend on `frontDoor.stem`
  only, so a later run without `-PrimaryOnly` adds region B's origins behind the same host.
  `Approve` and `Verify` expect two connections in this mode and four otherwise; `frontdoor-state.json`
  records the mode, and a mode change clears earlier approvals and verification.
- `Lockdown`, `DrainPrimary` and `RestorePrimary` refuse `-PrimaryOnly` and a primary-only state.
  Without the switch, parameters and validation are unchanged. Offline tests only; no Azure call.
  [Runbook](runbooks/DR-FRONT-DOOR.md#5-primary-region-first).

## 2026-10-29 - Step 8 can test the address users are given

- New optional `acceptance.gatewayUrl` (`https://<host>/<apiPath>`, no trailing slash or `/v1`).
  When set, staged Step 8 sends its gateway requests there, for example to a Front Door host, instead
  of the APIM URL recorded by Step 5. The configuration is refused for http, a trailing slash or `/v1`.
- `tests/Test-StagedStages.ps1` 467 checks (9 new); three mutants caught. Docs:
  [deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 8.

## 2026-10-29 - Stage 5 omits null optional admin gateway IDs

- An omitted `admin.gatewayResourceIds` became `[null]` in the generated parameters because
  PowerShell's `@($null).Count` is 1. ARM then refused `join(adminGatewayList, ',')` while writing
  admin settings. Stage 5 now removes null/non-string/blank optional entries and omits an empty list.
  Valid IDs and their order are unchanged; malformed nonblank APIM IDs are rejected, not hidden.
- Stage 5 also refuses a missing/malformed required Stage 4 admin client ID before writing settings.
  Offline actual-Stage-5 parameter regression fails on the original code and covers missing/null/mixed
  lists, valid IDs, malformed IDs and disabled admin. No live Azure/customer deployment was performed.

## 2026-10-29 - Stage 5 workbook strings stay literal across ARM deployments

- Stage 5 serializes workbook content before passing it to the nested workbook deployment.
  Previously ARM interpreted the Period dropdown's JSON-array string as a template expression,
  refusing even a no-`Apply` preview with `InvalidTemplate`. No Graph/RBAC change is involved.
- The workbook module accepts the serialized string without parsing/re-escaping it. Existing object
  callers retain their original serialization default; generated artifacts, configuration files and
  content digests are unchanged.
- Offline regression checks the compiled Stage 5 boundary and legacy fallback, rejects the original
  object transport as a negative control, and round-trips the actual chargeback dropdown/digest.
  [Recovery commands](runbooks/DEPLOY-STEP-BY-STEP.md#step-5-configure-the-apps-and-the-gateway).
  No Azure/customer command was executed.

## 2026-10-29 - Step 7 for an operator without a Microsoft Graph token

- With `entra.manualVerification`, staged Step 7 skips the delegated group snapshot, which needs the
  operator's Graph token, and leaves group membership to the sync timer (Graph application permission).
  Step 7 refuses `sync.mode` `delegated-snapshot` in this mode. Before: Step 7 failed with
  `snapshot_failed` after publishing the code.
- `tests/Test-StagedStages.ps1` 458 checks (5 new); four mutants caught. Docs:
  [deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 4.

## 2026-10-29 - Steps 4 and 5 for an operator without a Microsoft Graph token

- New optional `entra.manualVerification` (`confirmedBy`, `confirmedOn`). With it, staged Step 4 makes no
  Microsoft Graph call: the preview prints the Entra checklist with this deployment's IDs and admin host,
  and `-Apply` records the configured application and group IDs (`verification: manual`). The
  configuration is refused without every `entra.existing` ID and `groups[].groupId`, or with group members.
  Case: a Conditional Access policy refused the operator's Graph token in Cloud Shell (`AADSTS53003`).
- Step 5 reads the APIM identity's client ID from Azure Resource Manager (`identities/default`) instead of
  Microsoft Graph; lab check: the same client ID as Graph's `appId`. Workbook group names fall back to
  `groups[].groupDisplayName` when Graph is not readable.
- `tests/Test-StagedStages.ps1` 453 checks (11 new); five mutants caught. Docs:
  [deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 4.

## 2026-10-28 - Azure CLI token route for Claude Code, VS Code and Desktop setup

- `scripts/client/Set-ClaudeCodeGateway.ps1` and `Set-ClaudeDesktopGateway.ps1` accept
  `-TokenSource AzureCli` (default `Helper`, unchanged). The helper they write is the existing
  auto-sign-in CMD (`docs/examples/az-gateway-token-auto-login.cmd`) filled with the tenant and gateway
  scope from `config.json`; Claude Code and VS Code call it through `apiKeyHelper`, Desktop as a
  helper-script credential (always helper-script on this route, 300-second timeout for the first sign-in).
  The client file is checked without Node.js; Desktop uses the documented helper-script keys when Node.js
  is absent. `scripts/client/tests/Test-GatewayClients.ps1` 38 checks (5 new).
- Lab check: the generated helper returned a gateway token through the Azure CLI, and Claude Code 2.1.272
  answered through APIM with it. Desktop and a first interactive sign-in on a user laptop not run.
- [User onboarding](runbooks/USER-ONBOARDING.md) section 3.C documents the route.
## 2026-10-28 - Developer sign-in without an http://localhost redirect

- New optional `entra.browserSignIn` (default `true`). With `false`, Step 4 requires only the Windows
  broker redirect on the gateway app, and Step 7 writes `browserSignIn: false` into the client file;
  `ccof-token login` then uses the Windows broker and, without it, device code instead of the browser
  loopback. Default behaviour is unchanged. `https://localhost` does not replace `http://localhost`:
  MSAL Node 7 listens only on `http://localhost:<port>` and refuses other redirect URIs outside the broker.
  Client tests 61 (4 new), `tests/Test-StagedStages.ps1` 442, `tests/Test-QuickstartClient.ps1` 21;
  six mutants caught. Docs: [deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 4,
  [user onboarding](runbooks/USER-ONBOARDING.md), [clients](CLIENTS.md).
## 2026-10-28 - Step 4 verifies registrations an Entra administrator configured

- Staged Step 4 sends a Microsoft Graph change to an existing app registration or the admin enterprise
  application only when a required setting is missing (identifier URI, scope, v2 tokens, redirects,
  preauthorized clients, app roles, assignment required). Before, it always sent them, so an operator who
  is not an owner received `Authorization_RequestDenied` (HTTP 403) even when an administrator had set
  everything (customer deployment, 2026-10-28). `tests/Test-StagedStages.ps1` 437 checks; four mutants caught.
- [Deployment guide](runbooks/DEPLOY-STEP-BY-STEP.md) Step 4: Portal steps for an Entra administrator,
  and the Graph Explorer steps that grant the sync managed identity `GroupMember.Read.All` and
  `User.Read.All` (no Portal page exists for that grant).
## 2026-10-27 - Live run of the scripted DR phases; ledger fix for abandoned calls

- Live lab run with `main` fc53154 ([DR standby runbook](runbooks/DR-STANDBY-CLOUD-SHELL.md) section
  12.3): `Status`, the four `Promote` refusals, `Fence` (130 s), the Cosmos DB move (67 s), `Promote`
  (129 s) and `Failback -MoveCosmos` (219 s) worked as documented; the reconciler handed over from
  region A to region B and back with gate `passed`. `Enable-WorkspaceReplication.ps1` enabled replication
  on a test workspace in 71 s with SKU and retention unchanged; Azure refuses `-Disable` within one hour
  of enabling, and `-Disable` after the hour read back `enabled: false` in 7 s (`provisioningState` `Disabling`).
- Ledger: a client disconnect before any backend response (APIM `ResponseCode` 0, no
  `BackendResponseCode`) is now a failed request, so the continuity gate exempts it when it has no
  tokens. Before, four abandoned test calls made region A's gated reconciler refuse
  `ledger_attribution_missing`. [ADR 0036 amendment](adr/0036-continuity-coverage-baseline.md#amendment-2026-10-27-client-disconnect-before-a-backend-response);
  workbook digests updated in `tests/chargeback-shared-queries.test.ts`; UNKNOWNS DR-20 (cancelled
  streams) opened.
- Admin updates from a VM run live: Part A in about 10 minutes, `Update` 225 s, public access stayed
  `Disabled`. Fixed: `npm ci` at the repository root before the admin build on a fresh clone; the
  `publicNetworkAccess` read; runbook note on `""` with `az.cmd` on Windows. UNKNOWNS DR-19 resolved.
## 2026-10-27 - Admin publishing before Lockdown, admin updates from a VM, workspace replication script

- [ADR 0037](adr/0037-admin-publishing-after-front-door-lockdown.md) decision revised by the owner:
  the admin code is published before Front Door `Lockdown`. After `Lockdown`, deployment Step 7 and
  the DR `Code` phase read the admin app's `publicNetworkAccess` and, when it is `Disabled`, skip the
  admin package with the warning `admin_public_access_disabled` instead of failing with HTTP 403
  (`Publish-StgAdminPackage`, `infra/staged/Staged.Application.ps1`). `tests/Test-StagedStages.ps1`
  433 checks; four mutants caught.
- New `infra/admin/Update-AdminFromVm.ps1` (phases `Setup`, `Check`, `Update`) and
  `infra/admin/vm/admin-update.sh`: admin console updates and fix patches from a Linux VM inside the
  VNet, driven by Run Command from Cloud Shell; the VM builds the pushed commit with
  `admin/Build-AdminPackage.ps1` and publishes it with OneDeploy through a `sites` private endpoint.
  New runbook [ADMIN-UPDATE-FROM-VM.md](runbooks/ADMIN-UPDATE-FROM-VM.md) with the one-time setup
  and the per-update steps. `tests/Test-AdminVmUpdate.ps1` 35 checks (bash with stub commands, Git
  Bash and WSL); thirteen mutants caught. Not run against Azure (UNKNOWNS DR-19).
- `.gitattributes`: `*.sh` checked out with LF line endings.
- [ADR 0038](adr/0038-ledger-after-mid-month-switchover.md) option 1 implemented:
  `infra/dr/Enable-WorkspaceReplication.ps1` turns on workspace replication with a full-object PUT
  and prints the first whole billing month in the replica. `Invoke-DrFailover.ps1 -Phase Status`
  prints that date and warns `workspace_replication_partial_month` or `workspace_replication_off`.
  `-Disable` turns replication off the same way (DR-CLOUD-SHELL Undo).
  `tests/Test-WorkspaceReplication.ps1` 31 checks; ten mutants caught.
- Runbooks: [deployment](runbooks/DEPLOY-STEP-BY-STEP.md) Step 1 (replication when DR is planned)
  and Step 7 (admin skipped after Lockdown); [DR-CLOUD-SHELL](runbooks/DR-CLOUD-SHELL.md) Step 5 uses
  the script; [DR standby](runbooks/DR-STANDBY-CLOUD-SHELL.md) `Code` and `Status`;
  [Front Door](runbooks/DR-FRONT-DOOR.md) sections 2 and 3; [admin operations](runbooks/ADMIN-OPERATIONS.md).
## 2026-10-27 - Decisions on ADR 0037 and ADR 0038; Promote with region A unreachable (DR-18)

- `Invoke-DrFailover.ps1 -Phase Promote -SourceUnreachable '<reason>'`: when region A's settings
  cannot be read, Promote stops by default (`source_unreachable`, exit 3). With a reason of 10 or more
  characters (for example the Service Health incident ID) it promotes region B without fencing
  region A and records the reason, the read error and the time in the evidence file. Region A is
  read again before the gate is set and before region B is enabled; a region A that answers with a
  writer enabled stops Promote. `-Phase Status` reports `region_<A|B>_unreadable` instead of failing.
  `tests/Test-DrFailover.ps1` 73 checks; seven mutants caught. UNKNOWNS DR-18 resolved;
  [ADR 0036 amendment](adr/0036-continuity-coverage-baseline.md#amendment-2026-10-27-promote-with-region-a-unreachable).
- [ADR 0037](adr/0037-admin-publishing-after-front-door-lockdown.md) accepted: admin code is published
  from a host inside the VNet; temporary public access only with a recorded approval and a scripted
  re-disable; no Front Door route to the deployment endpoint. Until the private path exists, admin
  code is published before `Lockdown`.
- [ADR 0038](adr/0038-ledger-after-mid-month-switchover.md) accepted: workspace replication is enabled
  during the initial region A deployment; a Cosmos DB spend checkpoint is the planned durable fix.
  UNKNOWNS DR-17 stays open until it ships.
- Runbooks updated: [DR design](DR-ACTIVE-PASSIVE.md) failover step 6,
  [DR standby runbook](runbooks/DR-STANDBY-CLOUD-SHELL.md) section 12.1,
  [Front Door runbook](runbooks/DR-FRONT-DOOR.md) section 3.
## 2026-10-26 - Lessons from the first customer deployment; Front Door runbook

- Staged driver (`Read-StgConfig`): a trailing comma is reported as `staged configuration is not
  strict JSON` with the parser's line number; `privateDnsZoneIds` placed under `network` instead of
  `network.existing` is named instead of failing with `Cannot index into a null array`; the client
  aliases (`client.models`) are checked at Stage 0 with the same rule Stage 7 applies when it writes
  the client file. `tests/Test-StagedStages.ps1` 366 checks; six mutants caught.
- [Deploy CCOF step by step](runbooks/DEPLOY-STEP-BY-STEP.md): offline configuration check before
  Step 0, Cloud Shell `AZURE_CONFIG_DIR` and path errors, ephemeral Cloud Shell sessions (saving and
  restoring `.staged-state` with `tar`), and the errors met in the customer deployment.
- New [Front Door runbook](runbooks/DR-FRONT-DOOR.md) for `Invoke-DrFrontDoor.ps1` phases with the
  lab's measured times.
- Proposed decisions: [ADR 0037](adr/0037-admin-publishing-after-front-door-lockdown.md) (admin code
  publishing after Front Door lockdown) and [ADR 0038](adr/0038-ledger-after-mid-month-switchover.md)
  (budget ledger after a mid-month workspace switchover, UNKNOWNS DR-17).

## 2026-10-26 - DR-13: a backend breaker edit queues a project routing revision

- `PUT /api/v3/backends/{id}` with a changed `circuitBreaker` now moves each active, `verified`
  project whose pool includes that backend to the next revision (`pending publication`), so the
  publisher creates new pool members with the edited breaker. The verified pool serves until then.
  Each project write is ETag-guarded with a change record and audit line
  (`v3/backends/routing-revision`); the response lists `routing.queued` and `routing.failed`.
- Not moved: edits that leave the breaker unchanged, projects already pending, and projects with
  failover off (ADR 0034). Still open (UNKNOWNS DR-13): a `disabled with pool` project switched back
  on with the same fallbacks reuses its old pool, and a URL-only edit queues nothing.
- Code: `admin/src/backend-routing.ts`, `admin/src/v3.ts`; three new tests in
  `admin/tests/backend-routing.test.ts`. Runbooks: ADMIN-OPERATIONS backend failover,
  DR-CLOUD-SHELL 6.1. No live Azure state changed.

## 2026-10-26 - Optional APIM zone redundancy

- New optional `stage1.apimZoneRedundant` (staged) and `standby.apim.zoneRedundant` (DR standby),
  default `false`. `true` creates a new Standard v2 or Premium v2 APIM with `properties.zoneRedundant`
  (API `2025-03-01-preview`); the default path is unchanged and keeps API `2024-05-01`. The staged
  reader refuses a non-boolean value or a SKU other than `StandardV2`/`PremiumV2`; both readers print a
  warning for fewer than two units. Stage 1 verify and the DR Shells phase read the setting back.
  Zone redundancy is set only at creation ([enable availability zones](https://learn.microsoft.com/azure/api-management/enable-availability-zone-support)).
  Not deployed live; see UNKNOWNS APIM-ZR-01 to APIM-ZR-03.

## 2026-10-26 - Staged driver: existing-APIM diagnostics and outbound integration

- Added two optional flags under `apim.existing`, both default `false`. The driver changes a
  customer's existing APIM only when one is `true`; before this, both steps were manual for an
  existing APIM, which in a customer deployment on 2026-10-26 led to hand-run commands.
- `configureGatewayDiagnostics`: Stage 5 creates or updates the diagnostic setting
  `ccof-gateway-logs` (`GatewayLogs`, `GatewayLlmLogs`, resource-specific tables) to the Stage 1
  workspace, as `infra/staged/apim-service.bicep` does for a new APIM, and reads it back. A setting
  of that name sending to another workspace stops the stage with `apim_diagnostics_conflict`.
- `integrateOutboundVnet`: Stage 6 integrates the existing APIM on `network.existing.apimSubnetId`
  through the same ARM PATCH used for a new APIM (`az apim update` is not used: it sets the identity
  to None without `--enable-managed-identity true`, azure-cli `apim/custom.py`). The APIM's SKU is
  read at run time and must be Standard v2 or Premium v2; the identity must still be
  system-assigned afterwards. `Read-StgConfig` refuses non-boolean flags, a missing or
  other-subscription APIM subnet, `network.mode: create`, and the flags together with a new APIM.
- With either flag off, the Stage 1 and Stage 5 previews print a one-line note naming the manual
  step. Docs: [DEPLOY-STEP-BY-STEP](runbooks/DEPLOY-STEP-BY-STEP.md),
  [STAGED-DEPLOYMENT-V2](runbooks/STAGED-DEPLOYMENT-V2.md#configuration-file).


## 2026-10-26 - DR-08: scripted promotion and failback

- Added `infra/dr/Invoke-DrFailover.ps1` (functions in `infra/dr/DrFailover.psm1`) with phases
  `Status`, `Fence`, `Promote`, `Failback` and `RemoveAdoption`. Each phase except `Status` previews
  without `-Apply`, reads back every app setting it changes and writes an evidence file. Promote refuses
  while Region A writes or while Cosmos DB does not write in Region B, and sets the continuity gate and
  coverage start before enabling Region B. Failback fences Region B first; a stop at any later step
  leaves both regions fenced. Cosmos DB moves only with `-MoveCosmos`; Front Door and the workspace
  switchover are not changed (the workspace calls are printed). Steps:
  [runbook section 12](runbooks/DR-STANDBY-CLOUD-SHELL.md#12-scripted-promotion-and-failback).
- Added `failover.ledgerCoverageStartAt` to `dr.config.json` (canonical UTC milliseconds).
- Tests: `tests/Test-DrFailover.ps1`, offline with a fake `az`. Not yet run against Azure.
## 2026-10-26 - DR-08 full-cycle lab drill

- Ran failover, Region B promotion, workspace switchover, and failback to Region A in the Fabrikam lab.
  Results are in [STATUS](STATUS.md#disaster-recovery-implementation). New open items: DR-15 (Region B to
  East US 2 Foundry connection resets), DR-16 (fallback capacity), DR-17 (a mid-month workspace
  switchover leaves the ledger incomplete). DR-04 resolved.
- Failover runbook step 4: the switchover REST call needs a JSON content type and body `{}`.

## 2026-10-26 - Continuity gate: one-time baseline adoption

- Continuity gate: an unattributed ledger row for a failed request with no token count of any kind
  (a backend timeout or connection failure, which never carries the gateway's attribution trace) is
  reported as `unattributedFailedRequests` and no longer refuses. Other unattributed rows still
  refuse. The reconciler reads the ledger's `requestFailed` column; an answer without it is treated
  as unknown.
- Fixed: the reconciler refused `RECONCILER_LEDGER_COVERAGE_START_AT` as stored by App Service. The
  platform drops zero milliseconds (`…34.000Z` reads back as `…34Z`), and the parser required exactly
  three fractional digits. Both continuity timestamps now accept a UTC `Z` instant with or without
  fractional seconds and are compared in normalized form.
- Added `RECONCILER_LEDGER_BASELINE_ADOPT`. With the gate `on` and a value equal to
  `RECONCILER_LEDGER_COVERAGE_START_AT`, a run accepts current-period budget states that have no
  coverage marker and stamps the marker on every state it writes. A different marker, a log gap,
  unattributed usage and a spend decrease still refuse. The run line reports
  `continuityBaselineAdopted`. Decision: [ADR 0036 amendment](adr/0036-continuity-coverage-baseline.md#amendment-2026-10-26-one-time-baseline-adoption).
- Resolved DR-13: the Region B 504s in the 2026-10-25 drill came from the drill's injected backend
  address; the backend was restored on 2026-10-26. Resolved DR-14: activity-log evidence shows no
  model API existed on the lab gateway before diagnostics began.

## 2026-10-26 - DR-05R: coverage-aware continuity gate

- Replaced month-start and recent-event heuristics with bidirectional correlation checks between
  backend-forwarded model requests and LLM usage rows, a verified diagnostics-coverage start, and a
  persisted period marker. Quiet periods and late first requests no longer fail solely for lacking
  an earlier event.
- Added `RECONCILER_LEDGER_COVERAGE_START_AT`. Gate-on settings require a canonical UTC millisecond
  timestamp; current-period budget states without the matching marker and any spend decrease remain
  fenced.
- Passed the optional gate and coverage settings through quick-start/staged Bicep, Core D2, standalone
  reconciler answers, and manual app-settings generation. Config validators reject a missing or
  malformed coverage start before deployment.
- No live Azure settings, routing or writer state changed. The lab's existing October states remain
  blocked because diagnostics began after the month started and no coverage marker was persisted.

## 2026-10-26 - DR-08: verify circuit-breaker settings on publication

- APIM route read-back now verifies breaker interval, ranges, trip duration, `Retry-After` handling
  and failure count before accepting a published project revision. This is required to verify any
  future timeout-cooldown adjustment; `tests/Test-ProjectRouting.ps1` covers mismatched read-back.
- A backend breaker metadata change does not automatically queue a new project routing revision;
  toggling an unchanged pool can reuse its prior revision. The runbook warns operators not to assume
  a metadata-only change was applied. No live breaker setting changed.
## 2026-10-26 - Current full-DR lab state and writer fencing

- The guide and DR status ledger now record the 03:22 IST readback: Front Door's primary-origin drill fault remained active, Cosmos wrote in Central US, both `syncEntitlement` and `reconcileBudgets` timers were disabled in A and B, and B's continuity gate remained `on`. The workspace switchover window had not opened; its earliest time is 2026-10-26T07:09Z (12:39 IST). No writer promotion or failback is claimed; the last workspace readback at 01:50 IST showed no switchover, and the eligibility time had not arrived. No drill screenshot was retained; sanitized query results are documented instead. Documentation only; no code or live Azure state changed.

## 2026-10-26 - Region B 504 evidence in the DR standby guide

- [Section 11.2](runbooks/DR-STANDBY-CLOUD-SHELL.md#112-traffic-to-region-b) records the gateway-log result: 16 HTTP 504s on region B (2026-10-25T19:21:04Z-19:48:42Z), all on the priority-1 backend member, `request-forwarder` / `backend` / `Timeout`, no `BackendResponseCode`; the same window had 15 HTTP 200s from the Central US fallback and one from the priority-1 member. This narrows the symptom only; root cause and why the fallback was not selected on each 504 are unknown, and region B remains not qualified. Documentation only; no identifiers added.

## 2026-10-25 - DR standby region guide for Azure Cloud Shell

- New runbook [DR standby region in Cloud Shell](runbooks/DR-STANDBY-CLOUD-SHELL.md): prerequisites, durable (`clouddrive`) state, a field-by-field `dr.config.json` reference with a complete valid example, P0-P2 and the region B driver phases (`Data`, `Shells`, `Grants`, `Config`, `Network`, `Code`, `Verify`) as preview then `-Apply`, resuming after the 20-minute timeout, and post-checks.
- Scope stated in the guide: the region B driver has only offline tests and no recorded live run; Front Door Premium, end-to-end failover and failback, and the production continuity gate are not done. The serverless-to-provisioned Cosmos change is one-way. Documentation only; no code changed.

## 2026-10-25 - DR-05: ledger across two gateways, continuity gate

- Reconciler: optional `RECONCILER_LEDGER_GATEWAY_RESOURCE_IDS` (comma-separated, 1-4 distinct APIM resource IDs). `RECONCILER_LEDGER_GATEWAY_RESOURCE_ID` stays valid; with both set the single ID must be in the list, otherwise the run logs `settings_invalid` with `RECONCILER_LEDGER_GATEWAY_RESOURCE_IDS:single_not_in_list`.
- `analytics/ledger.kql`: `CcofUsageLedger` takes one APIM ID or a comma-joined list, filters with `in~`, and keeps one row per `gatewayRequestId`, so a request in both gateways' logs counts once. The workbook and admin chargeback digests change with the ledger text.
- Workbook answer `gatewayResourceIds` and admin setting `ADMIN_GATEWAY_RESOURCE_IDS` (same rules); without them the workbook and admin queries are unchanged.
- Deployment: `reconciler.ledgerGatewayResourceIds` (quick-start/staged Bicep, Core D2), `gatewayResourceIds` (reconciler answers), `ledgerGatewayResourceIds` (manual helpers). Without a list the rendered settings are byte-identical (`tests/Test-DrLedgerGateways.ps1`). The standalone reconciler package now includes `dist/contracts`.
- Initial continuity gate implementation, off by default, used month-start and recency heuristics.
  Those checks were replaced by DR-05R on 2026-10-26; see the entry above.

## 2026-10-25 - Two-region backend failover drill

- [Drill record](DR-NOVICE-WALKTHROUGH-2026-10-25.md#two-region-backend-failover-drill-central-us-account-in-a-second-subscription): SASLAB1's fallback moved to a Foundry account in Central US in a second subscription of the same tenant. When the primary answered 404, the breaker opened and Central US served 22 of 26 calls; traffic returned to the primary after the fault.
- Fix (N-20): a primary that does not answer never opened the published breaker, which counted only response codes; an unreachable primary timed out on every call (0 of 4 failed over). `infra/dr/ProjectRouting.psm1` now publishes `failureCondition.errorReasons` `BackendConnectionFailure` and `Timeout` with every enabled breaker and treats a member without them as unverified. Two new checks in `tests/Test-ProjectRouting.ps1` (26 pass); each was shown to fail with its line removed. Live: Central US served 9 of 12 calls with `errorReasons`; revision 4 published by the fixed publisher failed over after 2 timeouts. Pools verified earlier keep the old breaker until a new revision is published ([DR runbook 6.6](runbooks/DR-CLOUD-SHELL.md#66-drill-prove-that-a-fallback-serves-workstation)).
- [DR runbook](runbooks/DR-CLOUD-SHELL.md): 6.1 covers a fallback account in another subscription and the region-shared Claude quota (N-23). The new 6.6 is a reversible drill that changes the pool member URL. A rejected private endpoint connection cannot be approved again (N-21), and deleting a deployment or lowering its capacity did not cause a failover (N-22).

## 2026-10-25 - DR walkthrough from the documentation

- [DR walkthrough](DR-NOVICE-WALKTHROUGH-2026-10-25.md): a first-time operator followed the README and linked guides in Azure Cloud Shell. In the Fabrikam lab, P0-P2, per-project failover and workspace replication were applied; D1-D6 remain unavailable. In a fresh Contoso sandbox, Stages 0-8 were applied (Stage 8 from the workstation); P2 and workspace replication were applied; the sandbox had no Claude deployment, so there was no positive model call. 19 issues are logged with screenshots and fixes; the main blockers are standby identity grants, provisioned Cosmos and missing D1-D6 tooling.
- The walkthrough caught a false Stage 1 verification failure: Flex returned a null subnet when no VNet integration was configured. `Get-StgSite` now normalizes the value; a regression test failed before the fix and 357 staged checks pass after it (commit `088e400`).
- The second Contoso run also exposed missing admin-app preauthorization for Microsoft Azure CLI. `admin.extraAllowedClientIds` was set and Stages 4, 5 and 7 reapplied before the workstation Stage 8 run. Eight pseudonymised Cloud Shell screenshots cover the Contoso deployment and DR results; OCR of all 195 repository images finds no real identifier.

## 2026-10-24 - Step-by-step deployment guide

- BSL-06 measured on a temporary lab probe API (deleted afterwards): APIM `limit-concurrency` releases
  its slot when a streamed response's headers arrive, so a per-person concurrency cap does not bound
  BSL-05 bursts. ADR 0035 and UNKNOWNS updated.
- Portal routes gain live captures of the Register an application, New Group and Create a private
  endpoint forms and of the Logs page in KQL mode.

- Novice review (council): 16 findings addressed. The guide now covers the APIM choice (`apim.existing`
  or a new public bootstrap), the 3-8 character prefix, creating the resource group before the Step 1
  preview, the Portal deployment-name limit for Step 1, the complete Entra script for all three
  registrations (run in the Contoso test tenant and deleted), a full Step 6 build and check, the
  Application Insights read needed by Step 7, and a configuration-driven Step 8 with telemetry by
  request ID. Placeholders in commands use `REPLACE-...`, which `cmd.exe` does not treat as redirection.
- Lab brought to the branch head: Stage 3 added one missing Cosmos data-role grant; Stage 5 replaced
  the gateway policy that still carried the rejected BSL-05 reservation; Stages 6, 7 and 8 verified.
  SASLAB1 STD limits and person budget restored to their values before the budget tests
  (person 500,000 and group 2,000,000 tokens a day; 25,000 CCU a month); Stage 8 showed
  `person-quota-remaining 499980`.

- [Deploy CCOF step by step](runbooks/DEPLOY-STEP-BY-STEP.md): steps 0-8, each with what it does, the
  permission needed, the driver command, Azure CLI commands, the Portal route and a check with
  screenshots. README and the runbooks index point to it first.
- Run screenshots are read-only driver previews of every step against the Fabrikam lab (2026-10-24),
  in the current step numbering. Read-only Azure CLI commands from the guide were run against the lab;
  the Entra `az ad` and Graph commands were run in the Contoso test tenant and the objects deleted.
- Nine more Portal pages captured live (subscription access, resource providers, resource group,
  APIM, Foundry, Cosmos, APIs, group members, custom template deployment). The pseudonym map now also
  covers the operator's surname, email domain and avatar initials, and an abbreviated sandbox
  subscription name in one earlier image; an OCR sweep of all 161 repository images finds no real
  identifier.

## 2026-10-24 - Documentation for new readers, pseudonymous screenshots

- README: what CCOF is, how it works in five steps, a "which guide to read" table, one current-release
  table and four screenshots. New [glossary](GLOSSARY.md) and [budgets and spend pacing](BUDGETS.md).
- Superseded pages carry a **Historical**, **Design record** or **Test record** line at the top;
  the runbooks index gives the reading order. The Portal deployment workbook has a linked module list.
- Main guides state Admin 3.3.0 and who uses them; references to an unpublished commit were removed.
- 35 links to unpublished ADRs, status pages and images became plain text; `tests/docs-links.test.ts`
  fails on any relative Markdown link or image that does not resolve.
- Screenshots: stage-run and budget-test terminal captures re-rendered from the original transcripts,
  admin console recaptured read-only from the Fabrikam lab (writes blocked), and 13 Portal pages
    captured live from the signed-in Fabrikam lab Portal on 2026-10-24, each checked for its expected
    value, with page text replaced by pseudonyms before capture. Names, IDs, subscriptions and hosts are pseudonyms of the same shape; OCR of all 55
  changed images finds none of the real values. Lab environments are named Fabrikam lab and Contoso.

## 2026-10-24 - Budget soft limit and spend pacing

- [ADR 0035](adr/0035-budget-soft-limit-and-spend-pacing.md): the gateway did not apply the
  reconciler's per-minute ceiling (BSL-01), so budget overshoot was bounded only by the ledger delay.
- Reconciler: optional `RECONCILER_SOFT_LIMIT_PERCENT` and `RECONCILER_PACING_WINDOW_MINUTES`.
  The ceiling spreads the remaining budget over one window, and over two from the soft limit on.
  `budgetState` gains `softLimitPercent`/`softLimitReached`; the budget log line gains `softLimitReached`.
- Gateway: keeps the resolver's ceiling in its cached decision and applies
  `ccof-limit-person-budget-pace` (key `pb:<project>:<oid>:<ceiling>`).
- `/usage` and `ccof-usage` show a soft-limit warning; admin Reconciler/Budgets show `warning`.
- Paced ceiling rounded down to a power of two, so the gateway's pace counter key changes only when
  the remaining budget halves. Live runs: $25 budget ended at 108.1%, $35 at 106.0% (ADR 0035).
- Live run 3 on the lab: $15 load against a $52.11 budget ended at 100.3%; warning at 81.9%,
  205 pace 429s, block 5 s after the budget was marked exhausted (ADR 0035).
- Deployment: quickstart/staged app settings, core answers schema and examples (80 / 30); answers reject a window shorter than the schedule interval.

## 2026-10-23 - DR routing, admin 3.3.0 and prerequisites, proven live

- Per-project optional backend failover (ADR 0034): routing contract, sync/resolver
  `routeBackendId`, gateway validation and forwarding, admin Backends page with optional circuit
  breaker, project failover section, `routing/pending` and `routing/{id}/publication`.
- `infra/dr/Publish-ProjectRouting.ps1` publishes project pools; `infra/dr/Invoke-DrPrerequisites.ps1`
  runs P0 discover, P1/P2 bootstrap (secondary VNet, DNS links, peering, identity shells) and verify.
- Gateway policy deployed as per-section policy fragments: Standard v2 began refusing API policy
  documents over 16 KiB (documented limit 512 KiB).
- Live: Contoso and Fabrikam lab P0-P2 in Central US; Fabrikam lab Stages 5 and 7; SASLAB1 failover drill with
  restore and switch-off; test quotas restored. Third subscription still HTTP 403.
  Evidence: [DR implementation](design/DR-IMPLEMENTATION.md#implemented-and-proven-2026-10-23).

## 2026-10-23 - DR implementation branch and prerequisite contract

- Started the DR work from the single-region Admin 3.2.0 state (now `feat/admin-console-v2`). DR-01 defines prerequisite-first
  identity/network preparation and a staged rollout in [DR implementation](design/DR-IMPLEMENTATION.md).
- [ADR 0034](adr/0034-dr-project-routing-and-prerequisites.md) replaces unconditional pools with
  project-specific optional failover, off by default. Backend registration does not authorize project
  routing; compatible fallback selection, isolated breaker scope, verified publication and audit are
  required. No admin/gateway behaviour changes are implemented in this packet.
- Read-only ARM discovery: Fabrikam lab and Contoso visible; the supplied third subscription and its exact
  APIM/Foundry targets return HTTP 403. Identifiers/evidence stay in session-private inventory files.
  No deployment, inference-spend test, consent or resource mutation was performed.
- Existing stages 0-8 are not renumbered. Runtime backend administration, pool publication, accounting
  continuity, data replication, edge deployment and failover drills remain separate roadmap packets.

## 2026-10-23 — DR diagram: original Azure icons and network boundaries

- Preserves the left-to-right layout with active/passive application regions in the middle and
  managed Foundry, Log Analytics and Cosmos services on the right.
- Uses original Microsoft Azure SVG icons, embedded for offline viewing. Front Door, WAF and subnet
  icons were added from the same Microsoft V24 collection; provenance and hashes are recorded.
- Regional VNets show separate APIM/Functions outbound-integration subnets and private-endpoint
  subnets. Cosmos and Log Analytics stay outside VNet boundaries. Monitor private endpoints connect
  to a shared AMPLS for private queries; APIM diagnostic ingestion uses the managed Microsoft channel.
- Reproducible vector/PNG generator: `docs/diagrams/dr-network-architecture.py`.
  Design only; no Azure deployment changes.

## 2026-10-23 — DR diagram: Standard v2 and Foundry backend resilience

- Updated the proposed DR diagram and ADR 0033 to use two Standard v2 APIM instances, private
  inbound through Front Door Premium (WAF and built-in DDoS protection), with outbound VNet
  integration rather than Standard v2 VNet injection.
- Added multiple illustrative Foundry members, model-specific local/remote priority pools and
  per-member circuit breakers. Documented cooldown, exhausted-pool failures, independent gateway
  breaker state, shared quota and no replay of partially delivered streams.
- The design requires private remote routing, identity grants and actual-backend accounting.
  Updated the PNG and browser HTML. No infrastructure or application behaviour changed.

## 2026-10-23 — Disaster recovery design (active/passive)

- [DR-ACTIVE-PASSIVE.md](DR-ACTIVE-PASSIVE.md) and [ADR 0033](adr/0033-dr-active-passive.md):
  - East US 2 active, Central US passive.
  - Front Door Premium with WAF.
  - Two APIM Premium v2 instances.
  - Cosmos with one write region and one read region, Session consistency.
  - One Log Analytics workspace replicated to Central US.
  - Fail-closed budgets with a ledger continuity gate before the reconciler restarts.
- East US + West Central US was rejected: neither region offers APIM Premium v2, and West Central US
  is not a Log Analytics replica location.
- Diagram: `docs/diagrams/dr-active-passive.mmd`, rendered to `docs/images/dr/dr-active-passive.png`.
  Design only; nothing deployed.

## 2026-10-23 — Developer self-service usage (`/usage`)

- Resolver route `POST /api/me/usage` (`src/resolver/my-usage.ts`), gateway API `ccof-usage`
  (`GET /me/usage`, policy `infra/gateway/policy/my-usage.template.xml`), client `ccof-usage` and the
  Claude Code `usage` skill. No new Azure resource, Entra app or permission. Staged Stage 5 deploys the
  API; Stage 7 the resolver. See [USAGE-SELF-SERVICE.md](USAGE-SELF-SERVICE.md).
- Tests: resolver 4, gateway render 4, client 3; 7/7 mutants caught.
- Live on Fabrikam lab: $10.09 of real calls; `/usage`, the admin reconciler snapshot, admin chargeback and the
  load script's own total all equal 1,008.7586 CCU. Fabrikam lab reconciler timer is now enabled
  (`reconciler.timerEnabled: true`).

## 2026-10-23 — Developers CSV includes user names

- Chargeback > Developers > Export CSV adds `displayName`, `userPrincipalName` and `nameLookup` after
  the `person` object ID (`admin/ui-v3/lib/user-names.ts` `withUserNames`). The object ID stays the
  accounting key. Names come from the same in-memory Graph lookup as the tables, so they need
  `ADMIN_USER_NAMES_ENABLED=true` and `User.Read.All`; otherwise the columns are empty and `nameLookup`
  states why (`disabled`, `permission_required`, `not_found`, `unavailable`).
- The UPN is the sign-in name; it can differ from the Entra `mail` attribute, which is not read.
- Tests: `admin/tests/csv-user-names.test.ts` (2; a mutant dropping the UPN fails); admin 116 pass; demo
  export checked in Edge (224 rows, all resolved).

## 2026-10-22 — Deployment, admin operations and user onboarding guides

- Added [deployment runbook](runbooks/DEPLOYMENT-RUNBOOK.md): Entra app/group/managed-identity
  configuration tables, required Graph grants, resource/access-team JSON handoff, network/endpoint/DNS
  prerequisites, stages 0-8, Portal screenshots, recovery and acceptance.
- The one-hour execution target explicitly assumes resources, approvals and network readiness;
  the current templates do not import arbitrary precreated managed identities or provide a
  read-only Stage 4. No unmeasured greenfield one-hour guarantee is claimed.
- Added [admin operations](runbooks/ADMIN-OPERATIONS.md): project/group onboarding, token and money
  budgets, retirement, removal limits, audit, and Portal/APIM/registry steps for another Foundry backend.
- Added [user onboarding](runbooks/USER-ONBOARDING.md): `onboarding.json` versus `config.json`,
  self-service sign-in/setup, user-context Intune packaging and detection examples, rollback,
  and the distinction between file detection, user sign-in and actual gateway acceptance.
- Reused labeled historical Portal references and added three synthetic 3.2 console screenshots.
  Intune tenant rollout and universal Desktop packaging remain explicitly unverified.
- Final Contoso Stage 8 rerun passed its configured negative/authentication matrix; no model call
  was admitted because the sandbox remains Marketplace-blocked. This is not positive inference proof.

## 2026-10-22 — Admin 3.2.0 bug bash (live in Contoso)

- Sync: memberships of retired projects no longer count in the removal-fraction base, which had made the
  limit easier to pass for other projects' removals (`src/sync/plan.ts`, regression test in `tests/sync-plan.test.ts`).
- Change record: a write that raised an error is recorded as `unconfirmed` (it may have been applied),
  not `failed`.
- Removal limits: an expired override can be switched off; the console no longer offers to keep an
  expired expiry.
- Stage 4 preauthorizes `admin.extraAllowedClientIds` (for example Azure CLI) on the admin app and reads it
  back; before, those clients hit AADSTS65001 although `ADMIN_ALLOWED_CLIENT_IDS` accepted them.
- Live (Contoso, Stages 3/4/5/7 reapplied): 26 API and security checks pass (401 for missing, forged,
  tampered and ARM tokens; no foreign CORS origin; 413/422/412/428 on bad limit writes; 400 on query
  injection attempts). The sync read the admin override (`removal_limits_from_admin`, 7 / 0.25). Retiring
  test project CONLAB3 removed its membership at the next run without reading its group. The change
  record lists each step. Independent security review: no findings.

## 2026-10-22 — Admin 3.2.0: project retirement, removal limits, change record

- **Retire project** (V3 project Settings, `POST /api/projects/{id}/retire`, If-Match and the project ID
  repeated in the body). Sets `status: "retired"` and `retiredAt`; edits then return 409
  `project_retired`. The sync removes all memberships of a retired project at its next run without
  reading its groups, outside the removal limits (`src/sync/plan.ts`, `src/sync/run.ts`). Other
  non-active statuses still freeze the project.
- **Removal limits** page and `GET/PUT /api/v3/sync/removal-limits`: an override of
  `SYNC_MAX_REMOVALS_PER_RUN` / `SYNC_MAX_REMOVAL_FRACTION` with reason and expiry (≤ 90 days), stored
  in `adminConfig`. The sync reads it when `SYNC_LIMITS_CONTAINER` is set; a missing, invalid, expired
  or unreadable override falls back to the app settings (`src/sync/removal-limits.ts`).
- **Change record**: every admin change (projects, catalog, removal limits) is written to `adminConfig`
  before it is applied and completed with its result; if it cannot be written, the change is refused
  with 503 `change_log_unavailable` (`admin/src/change-log.ts`). Audit has a Change record / Telemetry
  source switch; project Activity reads the change record. `GET /api/v3/audit/changes`.
- Staged deployment: Stage 3 assignment `sync-limits-reader` (Cosmos Built-in Data Reader on
  `adminConfig`, only with the admin app); Stage 5 sets `SYNC_LIMITS_CONTAINER=adminConfig` with the
  admin app. `tests/Test-StagedStages.ps1` checks both.
- [VDI upgrade](ADMIN-V3-VDI-UPGRADE.md) section 9: admin and sync packages, the sync grant and setting.
- Tests: admin 114, sync 237 (1 skipped), staged 355 checks; 11/11 mutants caught (control load
  failure reported separately); Edge check of retire, removal limits, audit in both themes and as reader.

## 2026-10-22 — Admin 3.1.0: Entra names and admin-only VDI upgrade

- V3 displays current Entra display names/UPNs beside full object IDs in Overview, Chargeback
  Developers, Budgets/Reconciler and Audit/Project Activity. Accounting, CSVs and filters keep IDs.
- Authenticated, bounded Graph lookup using the admin managed identity, enabled with
  `ADMIN_USER_NAMES_ENABLED=true` and Graph application `User.Read.All` with tenant admin consent.
  Missing users, denied permissions and provider failures keep IDs and other data available.
- Names are memory-only. Browser cache uses remaining server freshness, translated for clock
  skew, instead of restarting a five-minute TTL. Server lookup (including token acquisition) and
  browser queue have deadlines; failing batches cancel sibling requests.
- Added [manual VDI upgrade](ADMIN-V3-VDI-UPGRADE.md): existing managed identity consent, SPA
  redirect, private publishing, settings, verification and rollback. No changes to the gateway,
  sync, reconciler, APIM policies or deployed permissions.
- 108 admin tests, build/package, Edge UI/failure checks and the repository packet gate pass.

## 2026-10-21 — Network is the last setup stage

- New stage order: 0 checks, 1 resources, 2 schema, 3 grants, 4 Entra, 5 configuration,
  **6 network**, 7 code and data, 8 acceptance. As in the manual deployment, the customer usually
  builds the network; stages 2-5 do not need it, and Stage 7 requires it.
- `network.mode: verify` is the default: Stage 6 changes nothing and runs
  `scripts/manual/Test-NetworkConfiguration.ps1` (read-only) against the Stage 1 resources; a FAIL
  row stops it. `existing` and `create` (lab) remain opt-in.
- Templates and ARM deployment names follow the numbers: `stage2-schema`, `stage3-grants`,
  `stage5-config` (+ `stage5-api-telemetry`), `stage6-network`. An existing `state.json` moves to
  the new keys on first read (backup `state.layout1.json`).
- Fixes found on the way: the network check never reached Azure (`& az` recursed into its own
  `Az` function), failed on unrelated same-named DNS zones, and changed the CLI default
  subscription (`az account set`); the schema stage could not be rerun after grants; Stage 7 could
  not be rerun after a successful snapshot ([B-16 to B-20](../BUGS-FOUND.md)).
- Portal walkthrough steps and screenshots renumbered to match.

## 2026-10-21 — Portal walkthrough on both Standard v2 deployments

- Playwright walked the guide's 20 Portal steps on the signed-in Fabrikam lab and Contoso Portals:
  20/20 and 19/20 pass; the remaining Contoso step is the APIs blade staying on "Service is getting
  ready..." while ARM lists the API ([report](STAGED-STDV2-RUNS-2026-10-20.md#portal-walkthrough-with-playwright)).
- Walker fixes in `tests/playwright`: blade-menu navigation for sub-blades without a stable deep
  link, IAM **Role assignments** tab and list filters, reuse of the signed-in tab and its Portal
  host, one re-read for slow blades, literal-string masking. Two weak expectations were tightened;
  a negative control shows the resolver Authentication check fails on the wrong blade.
- The staged guide embeds 13 masked Contoso captures (`docs/runbooks/images/staged-portal`).
  Pages that list people are not published.

## 2026-10-20 — Staged deployment bug bash and live recheck

- Stage 1 shared-RG ownership now uses exact prior deployment resource IDs; the inventory verifier
  ignores unrelated and later-stage resources.
- Stage 2 create-mode retries skip the authoritative network deployment when a VNet already exists
  with saved state, and refuse to rewrite an existing VNet when that state is missing. DNS-link
  checks support earlier deployment outputs.
- Stage 8 acceptance uses the configured project header. Dependency hashes now migrate only when
  saved outputs match exactly or the relevant ARM outputs confirm the stable projection.
- Logged findings B-10 through B-15 in [`BUGS-FOUND.md`](../BUGS-FOUND.md). Offline staged,
  customer-deployment, quickstart and public-manual checks pass. Stage 1, Stage 2 and Stage 8
  acceptance rechecks and the Stage 4 grant recheck pass in both Fabrikam lab and Contoso
  ([report](STAGED-STDV2-RUNS-2026-10-20.md)).

## 2026-10-20 — Standard v2 and private Foundry, Fabrikam lab and Contoso

- Stage 1 can create a keyless private Foundry account with Claude deployments
  (`foundry-account.bicep`; `modelProviderData` required, API `2025-10-01-preview`).
- Stage 2 integrates a Standard v2 APIM with the VNet (outbound) and creates the Foundry private
  endpoint with its three DNS zones.
- `sharedResourceGroup` and the guarded Stage 1 rerun: what-if must not change resources outside
  the deployment's prefix. State is bound to tenant/subscription/RG. Stage 8 correlates telemetry by
  this run's request IDs.
- Live: Fabrikam lab (shared RG) stages 0-8 with 200 responses; Contoso stages 0-8 with new
  Entra objects, Claude blocked by the sandbox subscription, Graph consent refused without an active
  admin role ([report](STAGED-STDV2-RUNS-2026-10-20.md)).

## 2026-10-20 — Manual Portal walkthrough and verification gaps

- Added click paths for the staged guide, Foundry setup prerequisites, Standard v2 outbound
  networking, IAM and Entra checks, and the operations that still need Bicep or CLI.
- Embedded five existing masked Portal screenshots beside the relevant steps. They are
  labelled historical navigation references, not new Fabrikam/Contoso deployment evidence.
- Real Playwright Portal probes for Fabrikam and Contoso reached the Microsoft sign-in page.
  Fresh blade captures and the requested Standard v2 runs remain blocked on sign-in and
  confirmation of the separate Fabrikam lab/personal subscription targets.
- Documented unresolved APIM integration, Foundry provisioning, cross-target state reuse
  (reproduced offline) and uncorrelated telemetry acceptance. Bicep compilation and existing
  stage tests pass but do not prove those missing behaviours.
- Playwright verified the rendered guide's five images and internal anchor. A broken-image
  negative control failed as intended, and restoring the image passed.

## 2026-10-20 — Stages 2-8 implemented and run live

- New entry points in `infra/staged`: `stage2-network.bicep`, `stage3-schema.bicep`,
  `stage4-grants.bicep`, `stage6-config.bicep` (+ `stage6-api-telemetry.bicep`), and the driver
  `Invoke-StagedDeployment.ps1` (stages 0-8: preview by default, apply, read-back, state).
  Configuration: `staged.config.example.json`.
- Stage 1: optional APIM moved into `apim-service.bicep` (what-if failed on the conditional scope);
  `BasicV2` allowed; outputs `names` and `apimName` for later stages.
- Live run in a new lab RG after deleting the Stage 1 RG: all nine stages verified, gateway
  401/200/403 matrix, Admin V3 with live chargeback data
  ([report](STAGED-LIVE-RUN-2026-10-20.md), 20 screenshots in `docs/images/staged`).
- Tests: `tests/Test-StagedStages.ps1` (stage boundaries with a negative control, Cosmos
  contract against the quickstart, driver and configuration checks).
- Runbook rewritten: [configurable staged deployment](runbooks/STAGED-DEPLOYMENT-V2.md).

## 2026-10-20 — Stage 1 resources-only proof

- Completed live provider verification of the existing staged templates in an
  isolated new lab RG: 20 template resources at read-back (Application Insights
  later auto-added four Failure Anomalies alert rules, recorded in the report);
  all four private/keyless service checks pass, and no schema, application settings or runtime grants were created.
  Existing inference/admin deployments were not write targets. APIM is deferred.
- Added a scoped work ledger and local Ironclad charter/gate without installing
  hooks or changing CI. The stage contract remains the existing resources-only
  template and recursive offline test.
- Added the Stage 1 [live report](STAGE1-LIVE-VERIFICATION.md) and
  [permission/configuration/runbook](runbooks/STAGED-DEPLOYMENT-V2.md).
- Full packet gate, root regression/type-check/build and 95 admin tests pass.
  Later-stage entry points, Admin V3 Azure acceptance and scale/accessibility
  verification remain pending.
