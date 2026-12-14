# Production deployment, step by step (Entra grants last)

This page is the operator checklist for a new production CCOF deployment with an existing network, an
existing APIM, an existing Foundry account and existing Entra app registrations. Microsoft Graph grants are
the final step. Infrastructure/code/DR were rehearsed in InfySim on 2026-12-13, with the same shape;
Graph-dependent sync and allowed-request/Stage 8 acceptance remained blocked on missing approved grants
(evidence: `CHANGELOG.md`, "InfySim rehearsal" entries; design: [CICD-ENTRA-LAST.md](../CICD-ENTRA-LAST.md)).

Measured durations come from that rehearsal. Each "Gate" is a point where the run stops until a person
confirms. Each step names who runs it and the role it needs.

| Part | What | Rehearsal time |
|---|---|---|
| A | Customer pre-checks (network, APIM, Entra apps, groups, Foundry, identities) | 15 min (if items exist) |
| B | Configuration review | 15 min |
| C | Pipeline runner and state storage | 10 min |
| D | Stages 0-7 (region A) | 45 min |
| E | DR region B (only if DR is in scope) | 60 min, plus up to 45 min APIM network link |
| F | Entra steps (last) and validation | 15 min, plus the Entra admin's time |
| G | Verification with a pilot user | 15 min |

Two ways to run Parts D and E. Both call the same script, so the stage state and the resume behaviour are the same.

- **CI/CD:** the customer's private repository runs [.github/workflows/deploy.yml](../../.github/workflows/deploy.yml)
  or [pipelines/azure-pipelines.yml](../../pipelines/azure-pipelines.yml). The approvals are environment
  gates.
- **Operator:** an operator runs `infra/staged/Invoke-StagedPipeline.ps1` from a VM inside the VNet (or a
  peered one).

---

### Local operator checkpoints (no Azure upload)

From the approved Git checkout root in PowerShell 7.2+, with production inputs in place:

```powershell
. .\infra\staged\Ccof-Operator.ps1
$CcofBackup = Save-Ccof
Test-CcofArmToken
Invoke-CcofCommand -Label stage7-preview -ScriptPath .\infra\staged\Invoke-StagedPipeline.ps1 -Arguments @(
    '-ConfigPath', '.\staged.config.json', '-StateDirectory', '.\.staged-state', '-Stages', '7'
)
```

`Save-Ccof` creates `$HOME/ccof-backups/ccof-yyyyMMddTHHmmssfffZ-xxxxxxxx.zip` locally.
Download every checkpoint to approved private storage before leaving an ephemeral shell. No Azure
credentials/profile is included; configs, state and logs may nevertheless be sensitive.
It preserves inputs, hidden primary/DR state, SCM snapshots, operator logs and the versioned helper
files, plus `ccof-backup.json` (exact source HEAD, dirty-path list and archived-file SHA-256 hashes).
It prunes `node_modules` and `generated/packages` before descent and refuses links in included paths.
Do not run a stage concurrently with a save. Source changes are not archived: retain the approved
commit and review any recorded dirty paths. For external operator data, run in that folder with
`Save-Ccof -SourceDirectory <clean-source-checkout>`.

Restore into a separate data folder, then copy **only reviewed inputs and state** into a fresh checkout
of the approved tested release. Never overlay old helper/deployment scripts on a newer release; source
helpers from `infra/staged` after restore. A checkpoint is not an Azure rollback or proof of acceptance.
The inventory is a corruption check, not a signature.

`Invoke-CcofCommand` logs both child streams to `<StateDirectory>/operator-logs`, rejects nonzero exits,
and saves in `finally`, including launch failures. For a clean update source with external configs/state,
pass `-BackupDirectory <operator-data> -SourceDirectory <source-root> -StateDirectory <absolute-state>`.
Backup failures are fatal; keep the shell open. Do not pass tokens/credentials as arguments or enable
token/debug tracing. `Test-CcofArmToken` requests expiry only; CA denial must be resolved by the policy
owner on an approved host, not by adding grants or weakening policy.

Private SCM publishing remains the default. Only with explicit change approval, dot-source
`infra/staged/Ccof-ScmWindow.ps1` and call `Open-CcofScm`: all app access settings are snapshotted
before changes, the main site is denied, SCM permits only the caller IPv4 `/32`, and restrictions are
read back before enabling public network access. Save/download the open-window checkpoint before
publishing. Always close and save, even after errors:

```powershell
try {
    # Approved publish command only; no main-site acceptance probes inside this window.
} finally {
    try { Close-CcofScm } finally { $CcofBackup = Save-Ccof }
}
```

Put `Open-CcofScm` inside the guarded operation too, or catch an open failure and close immediately.
After session loss, restore the latest downloaded checkpoint and close any `.staged-state/scm-window`
before other work. Close attempts every snapshot, verifies normalized readback, and retains active
snapshots on any failure. Never delete them to bypass recovery. If no post-open checkpoint was
downloaded, have the network owner recover the original settings/evidence; do not guess.
The helper is not recovery for Update-Ccof's separate release evidence.
These helpers authorize no new Entra grants or Graph ReadWrite permissions. Check existing approved
grants first; Graph-dependent acceptance stays pending until independently verified.

## Part A — Pre-checks with the customer teams

Confirm each row before starting. A missing row stops a later stage.

| # | Item | Owner / role | Check command |
|---|---|---|---|
| A1 | VNet in the networking RG with the subnets named in the config (APIM, private endpoints, Function App integration) and the cosmos + blob private DNS zones linked to the VNet | Network team: Network Contributor, Private DNS Zone Contributor | `az network vnet subnet list -g <net-rg> --vnet-name <vnet> -o table` |
| A2 | Existing APIM (StandardV2) with a system-assigned identity, injected in the APIM subnet | Platform team: Contributor on the CCOF RG | `az apim show -g <rg> -n <apim> --query "{sku:sku.name,mi:identity.type,vnet:virtualNetworkType}"` |
| A3 | Entra app registrations gateway, resolver, admin, with identifier URIs, scopes, roles and redirect URIs | Entra team (app owner) | `az ad app show --id <appId> --query "{uri:identifierUris,spa:spa.redirectUris}"` |
| A4 | Security groups (for example STD/PRM/CYB) exist; members are added in Part F | Group owner | `az ad group show -g <group> --query id` |
| A5 | Foundry account with the model deployments the config names (deployment names must match exactly) | Foundry owner | `az cognitiveservices account deployment list -g <foundry-rg> -n <account> --subscription <foundry-sub> -o table` |
| A6 | Pipeline identity (CI/CD service principal, managed identity or operator) roles, listed below | Subscription owner | `az role assignment list --assignee <id> --all -o table` |

Pipeline identity roles (A6), from the rehearsal:
- Contributor and Role Based Access Control Administrator on the CCOF resource group.
- Network Contributor and Private DNS Zone Contributor on the networking resource group.
- Storage Blob Data Contributor on the state storage account (Part C).
- **Reader on the Foundry account** in its own subscription. Without it Stage 0 fails with `Subscription '<id>' not found`.
- No Entra role and no Graph permission.

**Foundry in another subscription.** The pipeline can assign Cognitive Services User to the APIM identity only
if it may assign roles on the Foundry account. If it may not, set `"assignCognitiveServicesUser": false` on the
backend in the config. The Foundry owner then runs this after Stage 1 (region A) and after DR Shells (region B):

```bash
az role assignment create --role "Cognitive Services User" \
  --assignee-object-id <APIM principal ID> --assignee-principal-type ServicePrincipal \
  --scope /subscriptions/<foundry-sub>/resourceGroups/<foundry-rg>/providers/Microsoft.CognitiveServices/accounts/<account>
```

## Part B — Configuration review (`staged.config.json`, `dr.config.json`)

| Key | Production value | Why |
|---|---|---|
| `entra.deferGrants` | `true` | No stage calls Graph; Entra becomes Part F ([CICD-ENTRA-LAST.md](../CICD-ENTRA-LAST.md)). Requires `sync.mode: application-permission` and no `@me` editors. |
| `entra.manualVerification.confirmedBy` | real name or ticket, not the `<...>` placeholder | Recorded in the stage state |
| `stage1.minTlsVersion` | `"1.3"` | All Function Apps; the deployment (SCM) endpoint stays at 1.2 |
| `stage1.apimBackendTls13` | `true` | APIM backend TLS 1.3; accepted on StandardV2 and read back `True` in the rehearsal |
| `stage1.functionsPublicNetworkAccess` | `Disabled` for a private deployment | `Enabled` leaves the Function Apps public |
| `foundry.deployments` / group model lists | identical deployment names (for example `claude-sonnet-5-5` in both) | A mismatch leaves the model unreachable |
| `reconciler.ledgerCoverageStartAt` | the production go-live time (UTC, `Z`) | A copied STG value covers the wrong period |
| `workbook.resourceName` | a new GUID for production | A copied GUID collides with STG |
| `admin.extraAllowedClientIds` | `["04b07795-8ddb-461a-bbee-02f9e1bf7b46"]` if operators run admin API checks with the Azure CLI | Without it the admin API returns 403 `oauth_client_denied` to CLI tokens |
| `admin.graphEnabled`, `admin.userNamesEnabled` | `true` only if the admin identity gets the optional Graph grant in Part F | Stage 5 rewrites app settings; flags set by hand are removed |
| `backends[].assignCognitiveServicesUser` | `false` if the Foundry owner grants the role (Part A) | — |

Stage 1 is create-only: set the TLS keys before the first Stage 1 run.

Stage 0 validates the files and makes read-only Azure checks; it changes nothing:

```powershell
pwsh ./infra/staged/Invoke-StagedPipeline.ps1 -ConfigPath ./staged.config.json -StateDirectory ./state -Stages 0
```

## Part C — Runner and state storage

1. **Runner.** Stages 6-7 and DR reach private endpoints, so the runner must be inside the VNet or a peered one
   (self-hosted GitHub runner, Azure DevOps agent, or an operator VM). It needs PowerShell 7, Azure CLI, Node 22 and git.
2. **State storage.** Create a StorageV2 account with shared-key access disabled and a container, for example
   `staged-state`. If policy disables public access, add a blob private endpoint the runner can reach.
   The state URL is `https://<account>.blob.core.windows.net/staged-state/prod`.
3. **Before Stages 5, 7 and DR, every job** runs `npm ci --ignore-scripts --no-audit --no-fund` at the repository
   root (both templates do this). Without it Stage 5 fails with `build_failed`.
4. **CI/CD variables:** `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `CCOF_STATE_URL`,
   `CCOF_RUNS_ON` (the self-hosted runner label). For Azure DevOps, the service connection and the variable group
   named in the template.

## Part D — Stages 0-7 (region A)

Each command previews first; repeat with `-Apply` after review. A rerun skips verified stages and resumes at the
first stage that is not verified, using the state in the blob container.

Operator form. Use `-Stages 1,2` inside a PowerShell session; do **not** run `pwsh -File ... -Stages 1,2`,
which binds as stage 12.

```powershell
$p = @{ ConfigPath = './staged.config.json'; StateDirectory = './state'; StateUrl = '<state URL>' }
./infra/staged/Invoke-StagedPipeline.ps1 @p -Stages 0 -Apply   # read-only checks
./infra/staged/Invoke-StagedPipeline.ps1 @p -Stages 1,2         # preview
./infra/staged/Invoke-StagedPipeline.ps1 @p -Stages 1,2 -Apply
```

| Step | Command (`@p` as above) | Gate before it | Expected | Rehearsal |
|---|---|---|---|---|
| D1 | `-Stages 0 -Apply` | — | checks pass; no change | 24 s |
| D2 | `-Stages 1,2` then `-Apply` | review what-if: existing APIM/network show *Ignore*, no Modify/Delete | Cosmos, storage, Function Apps, schema | 7 min |
| D3 | Foundry owner grant (Part A) if `assignCognitiveServicesUser` is false | — | role on Foundry account | 1 min |
| D4 | `-Stages 3` then `-Apply` | **Gate: role assignments** (RBAC Administrator on the RG) | runtime grants | 8 min |
| D5 | `-Stages 4,5` then `-Apply` | — | Stage 4 records app IDs with `verification: deferred` and prints the Entra checklist; Stage 5 configures apps. Warnings `trigger_sync_deferred` are expected before code exists | 2 min |
| D6 | `-Stages 6,7` then `-Apply` | **Gate: network ready** (private DNS zones linked, subnets delegated) | private endpoints, VNet integration, code, seed data | 22 min |

CI/CD form: run the workflow with `apply: false` once (preview), review, then `apply: true`. The jobs stop at the
`<env>-gate-rbac` and `<env>-gate-network` environment approvals.

Checks after D6:

```bash
az functionapp list -g <rg> --query "[].{name:name,state:state,tls:siteConfig.minTlsVersion}" -o table
az apim show -g <rg> -n <apim> --query "customProperties" -o json   # ...Backend.Protocols.Tls13: True
```

## Part E — DR region B (only if DR is in scope)

1. **Preview run first.** The Data phase saves the Cosmos region and throughput plan
   (`cosmos-throughput-preview.json` under `<state URL>/dr`). The apply run refuses Data without it
   (`cosmos_preview_required`).
2. **Gate: review the Data plan** (added region, failover policy, RU/s).
3. **Approvals.** Shells (public APIM bootstrap) and Network (private endpoints) stop until approved. For the
   approved run only, set `CCOF_DR_APPROVALS` (GitHub) or `ccofDrApprovals` (Azure DevOps) to
   `PublicApimBootstrap,PublicFunctionAccess,PrivateNetworkChanges`, then clear it.
4. **Foundry owner grant** for the region B APIM identity after Shells (Part A command).

Operator form, from the repository root, with `AZURE_CONFIG_DIR` set (the DR scripts refuse without it outside Cloud Shell):

```powershell
$env:AZURE_CONFIG_DIR = "$HOME/.azure-dr"; az login
./infra/staged/Invoke-StagedPipeline.ps1 -SyncOnly pull -ConfigPath ./staged.config.json -StateDirectory <standby.stagedStateDirectory> -StateUrl '<state URL>'
./infra/staged/Invoke-StagedPipeline.ps1 -SyncOnly pull -ConfigPath ./staged.config.json -StateDirectory <standby.stateDirectory> -StateUrl '<state URL>/dr'
pwsh -NoProfile -File infra/dr/Invoke-DrPrerequisites.ps1 -Phase Discover  -ConfigPath ./dr.config.json -EvidenceDirectory <dr state>/prerequisites
pwsh -NoProfile -File infra/dr/Invoke-DrPrerequisites.ps1 -Phase Bootstrap -ConfigPath ./dr.config.json -EvidenceDirectory <dr state>/prerequisites [-Apply]
pwsh -NoProfile -File infra/dr/Invoke-DrPrerequisites.ps1 -Phase Verify    -ConfigPath ./dr.config.json -EvidenceDirectory <dr state>/prerequisites
foreach ($ph in 'Data','Shells','Grants','Config','Network','Code','Verify') { pwsh -NoProfile -File infra/dr/Invoke-DrStandby.ps1 -Phase $ph -ConfigPath ./dr.config.json }   # preview; add -Apply per phase after review
./infra/staged/Invoke-StagedPipeline.ps1 -SyncOnly push -ConfigPath ./staged.config.json -StateDirectory <standby.stateDirectory> -StateUrl '<state URL>/dr'
```

| Phase | Role | Rehearsal |
|---|---|---|
| Prerequisites Bootstrap | Contributor on the RG (two user-assigned identities) | 1 min |
| Data | Cosmos account Contributor | 6 min |
| Shells | Contributor | 2-5 min |
| Grants | RBAC Administrator on the RG | 4 min |
| Config | Contributor | 3 min |
| Network | Network Contributor + Private DNS Zone Contributor | 11 min; APIM outbound VNet link can take up to 45 min |
| Code, Verify | Contributor | 8 min |

Region B business timers stay disabled (standby). `Verify` confirms writers are off in B.

## Part F — Entra steps (last)

1. Generate the exact commands from the recorded state (no Graph call):

```powershell
pwsh ./infra/staged/Invoke-EntraFinalize.ps1 -ConfigPath ./staged.config.json -StateDirectory ./state `
  -StandbyStateDirectory <dr state> -OutputPath ./entra-steps.md
```

2. Hand `entra-steps.md` to the Entra admin. The steps and the role each needs:

| Step | What | Role |
|---|---|---|
| 1 | Enterprise applications (service principals) for gateway, resolver, admin | Application Administrator |
| 2 | Registration settings (scope, roles, preauthorized clients) | App owner |
| 3 | Admin redirect URIs `/api/console` and `/api/console-v3` for region A and B hosts | App owner |
| 4 | Assignment required on gateway and admin | Cloud Application Administrator |
| 5 | `CCOF.Projects.Write` / `CCOF.Projects.Read` to the console operators | Cloud Application Administrator |
| 6 | Graph application permissions `GroupMember.Read.All`, `User.Read.All`, `Application.Read.All` for the sync identity in **each** region | Privileged Role Administrator or Global Administrator |
| 7 | Optional: Graph for the admin identity (user names, group search), then set `admin.graphEnabled` / `admin.userNamesEnabled` and rerun Stage 5 | Privileged Role Administrator |
| 8 | Group members (pilot users first) | Group owner |
| 9 | Sync timer: no action; the next run reads the groups once step 6 exists | — |

3. **Gate: Entra admin done.** Validate (read-only Graph; the operator needs a signed-in user that can read applications):

```powershell
pwsh ./infra/staged/Invoke-EntraFinalize.ps1 -ConfigPath ./staged.config.json -StateDirectory ./state `
  -StandbyStateDirectory <dr state> -Validate
```

Exit 0 means every step passes. In the rehearsal: 15 PASS; the only MISSING items were the step 6 Graph grants,
which a Microsoft non-production tenant cannot grant.

## Part G — Verification

| Check | Command / action | Expected |
|---|---|---|
| G1 Health | admin `/api/health` with the function key, both regions | `ready`, auth configured, cosmos ok |
| G2 Console | open `https://<admin host>/api/console-v3` as an operator | sign-in, overview loads |
| G3 Sync | App Insights: `AppTraces \| where Message has 'ccof.sync.run.v1' \| top 5 by TimeGenerated` | `outcome: succeeded` after step 6 |
| G4 Pilot user | `./infra/staged/Invoke-StagedPipeline.ps1 @p -Stages 8 -Apply` from an operator workstation that reaches the state storage | allowed request succeeds; denied user gets 403 |
| G5 Claude Code | pilot runs the client set-up from [USER-ONBOARDING.md](USER-ONBOARDING.md) and sends one prompt | response; a ledger row appears |

Before step 6, the gateway returns 403 `not entitled` for every user, and the resolver returns 503
`entitlement_unavailable`. This is expected.

## After go-live

- Code updates: one build command and one update command, [UPDATE.md](UPDATE.md) (public, private and CI/CD paths, rollback).
- New Foundry account: [FOUNDRY-ONBOARDING.md](FOUNDRY-ONBOARDING.md) and the guided Backends page in the console.
- Self-service features (routing publish, history, Apply now) stay off unless enabled: [ADMIN-SELF-SERVICE.md](ADMIN-SELF-SERVICE.md).

## Changes an existing deployment sees when it updates to this release

From the release review against `main` (2026-12-13). New configuration keys are opt-in; with them absent, the
Stage 5 and DR app settings, role assignments, Cosmos containers and network settings are the same as on `main`.

| Change | Applies when | Effect |
|---|---|---|
| DR Front Door WAF: rule 931130 in anomaly scoring and the JSON body argument `url` excluded ([frontdoor.bicep](../../infra/dr/frontdoor.bicep), SS-11) | the DR Front Door is redeployed | The console can save backend URLs; before, the request was blocked ("The request is blocked"). The WAF is less strict for that one argument |
| Stage 5 calls `syncfunctiontriggers` on the sync and reconciler apps | every Stage 5 apply | Registers `applyControl` when enabled. A call error other than the tolerated "code not deployed yet" error fails Stage 5 after the settings were written; rerun Stage 5 |
| Stage 5 preview reads live app settings | every Stage 5 preview | Warns `appsettings_would_be_removed` with setting names only; read-only |
| Admin API: blank `If-Match` on backend PUT returns 428 (was 412); routing publish returns 400 `invalid_project_id` / 409 `project_retired` | those requests | Valid requests are unchanged |

## What cannot be undone, and stop points

| Action | Reversible? | Note |
|---|---|---|
| Stage 1 resources | Delete the resources; Cosmos and storage data are lost | Stage 1 refuses a non-empty RG unless `sharedResourceGroup` is true |
| DR Data (Cosmos region add) | Remove the region with `az cosmosdb update --locations` | Billing starts at once |
| Stage 5 app settings | Rerun Stage 5 with the previous config | Hand-added settings are removed; the Stage 5 preview warns `appsettings_would_be_removed` |
| Entra grants | Remove the assignment or permission | — |

Every stage can be stopped after its preview. A failed stage is rerun with the same command; the state records
only verified stages.

## Troubleshooting (rehearsal findings)

| Symptom | Cause | Fix |
|---|---|---|
| Stage 0 `Subscription '<id>' not found` | pipeline identity cannot read the Foundry subscription | Reader on the Foundry account |
| `-Stages 1,2` runs stage 12 or is refused | `pwsh -File` passed the list as one number | run inside a PowerShell session |
| Stage 5 `build_failed: npx tsc` | no `npm ci` at the repository root | `npm ci --ignore-scripts --no-audit --no-fund` |
| Stage 5 `trigger_sync_deferred` | no code yet before Stage 7 | none; Stage 7 registers the triggers |
| DR `Set AZURE_CONFIG_DIR` (exit 2) | outside Cloud Shell without a config dir | set `AZURE_CONFIG_DIR` before `az login` |
| DR Data `cosmos_preview_required` | no saved preview | run the preview first |
| DR Shells `public_apim_bootstrap_approval_required` | approval not given | set `CCOF_DR_APPROVALS` for that run |
| Admin API 403 `oauth_client_denied` with an az token | Azure CLI not allowed | `admin.extraAllowedClientIds`, rerun Stages 4-5 |
| Gateway 403 `not entitled` / resolver 503 `entitlement_unavailable` | Graph step 6 or group membership missing | Part F steps 6 and 8, then wait for the next sync run |
