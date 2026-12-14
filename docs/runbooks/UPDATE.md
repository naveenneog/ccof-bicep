# Update CCOF code: one build, one update

Use this page to ship a code update or fix patch to an existing CCOF deployment, in both regions. It
replaces the per-app commands from the older runbooks (admin A/B, sync A/B, reconciler A/B and resolver
one by one). You run **one build command**, then **one update command**:

```powershell
./infra/update/Build-CcofRelease.ps1 -ConfigPath <staged.config.json>
./infra/update/Update-Ccof.ps1 -ConfigPath <staged.config.json> -DrConfigPath <dr.config.json> -Access Private   # preview
./infra/update/Update-Ccof.ps1 -ConfigPath <staged.config.json> -DrConfigPath <dr.config.json> -Access Private -Apply
```

Leave out `-DrConfigPath` on a single-region deployment.

**What it never does.** It never runs a deployment stage, so Stage 5 cannot replace app settings. It never
writes an app setting, never changes a role, Cosmos or a network setting (one exception: the opt-in
`-TemporaryPublicAccess` below), and never deletes anything. It also proves this on every run. It reads
each app's settings before the deploy and again after it, and fails if any setting changed (values are
compared as hashes and never printed). Settings added by hand, such as `ADMIN_GRAPH_ENABLED` and
`ADMIN_USER_NAMES_ENABLED`, are kept. Region B business timers (`AzureWebJobs.syncEntitlement.Disabled`,
`AzureWebJobs.reconcileBudgets.Disabled`) must be `true` before the update starts and are checked again
afterwards.

## 1. Build the release (once per commit)

```powershell
git fetch; git checkout <commit or tag>      # the exact commit you were asked to ship
git status                                   # must be clean
./infra/update/Build-CcofRelease.ps1 -ConfigPath ~/ccof/staged.config.json
```

The build runs `npm ci` and `tsc`, then packages the resolver, sync, reconciler (with the configuration's
rate card) and admin. The result goes to `.ccof-releases/<yyyyMMdd-HHmmss-sha7>/` with `manifest.json`
(commit, Node version, and each zip's SHA-256 and size). Nothing is deployed.

- It refuses a dirty working tree and an existing release folder (exit 2). A failed build leaves no folder
  (exit 1).
- `Update-Ccof.ps1` checks every zip against the manifest (`release_tampered`). For the reconciler it also
  checks the rate card against the configuration (`rate_card_mismatch`), so a package built from a
  different checkout or configuration is refused before anything changes.

## 2. Preview, then apply

Without `-Apply` the command only reads. It lists every Function App from the stage state (region A,
`state.json` Stage 1) and the DR state (region B). For each app it shows public access, the method it will
use, the fence and the package:

| Column | Meaning |
|---|---|
| Method | `direct` (public), `private-endpoint` (deployed through the private endpoint from inside the VNet), `temporary-access` (opt-in, below) |
| Fence | `true` for region B sync/reconciler; anything else is refused unless `-AllowOpenFence` (only after a DR failover) |
| Action | `preview`, `deployed`, `not run` (after an earlier failure) |

If any app is refused, nothing is changed in any app. With `-Apply`, region B (the standby) goes first as
the canary, then region A. For each app the command:

1. Deploys the zip (`az functionapp deployment source config-zip`, which is OneDeploy on Flex Consumption).
2. Syncs the triggers (`syncfunctiontriggers`).
3. Reads back: the newest deployment record succeeded, the host is `Running`, and the expected functions
   are listed.
4. Checks the app settings are unchanged and the fence still holds.

If Conditional Access refuses the App Service resource token with `AADSTS53003`, the publisher
retries the same ZIP at the app's SCM OneDeploy endpoint using the authorised Azure Resource Manager
token and polls that deployment's ID. This is also used by Stage 7 and DR Code. Other CLI failures
are not retried through this path. Existing publishing RBAC and SCM connectivity are still required;
no credentials, Entra grants or access policies are changed. An ARM-token refusal or SCM 403 stops
the update. Full public access does not resolve a token refusal.
See [ADR 0044](../adr/0044-arm-token-package-publishing.md) and Microsoft's
[bearer-token publish example](https://learn.microsoft.com/azure/app-service/deploy-zip#deploy-without-zip-deploy-ui-in-kudu).

It stops at the first failure. Narrow a run with `-App resolver,admin` and/or `-Region A|B`.

**Exit codes:** `0` ok or preview, `1` deploy, readback or settings check failed, `2` refused before any
change, `3` access restore mismatch (temporary access only; act now, see the evidence folder).

## Path A: apps with public access

Use this from Azure Cloud Shell or any workstation when the apps' public network access is `Enabled`:

```powershell
./infra/update/Update-Ccof.ps1 -ConfigPath ~/ccof/staged.config.json -DrConfigPath ~/ccof/dr.config.json -Access Public
./infra/update/Update-Ccof.ps1 -ConfigPath ~/ccof/staged.config.json -DrConfigPath ~/ccof/dr.config.json -Access Public -Apply
```

An app with public access `Disabled` is refused under `-Access Public` (exit 2). Use Path B for it.

## Path B: private apps (public access Disabled)

**Run the update from inside the VNet.** `-Access Private` deploys through the apps' private endpoints and
changes no access setting. A push deployment to a Flex Consumption app behind a private endpoint must come
from a machine with network and private DNS access to that endpoint
([Deployment technologies: secured virtual networks](https://learn.microsoft.com/azure/azure-functions/functions-deployment-technologies#secured-virtual-networks)).
Uploading a zip to the app's deployment storage container does not deploy it
([Zip deployment for Azure Functions](https://learn.microsoft.com/azure/azure-functions/deployment-zip-push)),
so there is no storage-only route. This is why the 2026-12-11 STG update got SCM 403 from Cloud Shell
outside the VNet.

Any of these machines works:

- **The update VM from [ADMIN-UPDATE-FROM-VM.md](ADMIN-UPDATE-FROM-VM.md) Part A.** It already has git,
  the Azure CLI, Node.js 22 and PowerShell 7. Give its managed identity *Website Contributor* on every
  Function App, not only on admin. Then connect through Bastion or Run Command, and run:
  ```bash
  az login --identity
  git clone <repo> ccof && cd ccof && git checkout <commit>
  pwsh ./infra/update/Build-CcofRelease.ps1 -ConfigPath ~/ccof/staged.config.json
  pwsh ./infra/update/Update-Ccof.ps1 -ConfigPath ~/ccof/staged.config.json -DrConfigPath ~/ccof/dr.config.json -Access Private
  pwsh ./infra/update/Update-Ccof.ps1 -ConfigPath ~/ccof/staged.config.json -DrConfigPath ~/ccof/dr.config.json -Access Private -Apply
  ```
- **Azure Cloud Shell deployed into the VNet** (Cloud Shell VNet isolation) with the private DNS zone
  `privatelink.azurewebsites.net` linked. The commands are the same.
- **The self-hosted runner or agent** from Path C.

Outside the VNet the preview refuses each private app (`refused: SCM not reachable privately (run inside
the VNet)`, exit 2), and nothing is changed.

**Last-resort fallback: `-TemporaryPublicAccess`** (opt-in; needs a change approval because it briefly
changes the network posture). For each private app, one at a time, the command:

1. Writes the current access settings to `.ccof-releases/evidence/<time>/access-before-<app>.json`.
2. Sets the main site to deny all, and SCM to allow only your IP (`<ip>/32`, rule `ccof-update-temporary`;
   `-CallerIp` overrides detection).
3. Enables public network access, then waits until SCM stops answering 403, because the change takes
   time to propagate (up to 20 × 15 s). If SCM is still blocked, it stops with `scm_not_ready` and deploys
   nothing. Then it deploys and, **in a `finally` block**, restores the exact original public network
   access and rules, even when the deploy fails.
4. Reads the settings back, and returns exit 3 if they differ.

The app is reachable from that one IP for only the minutes of its own deploy.

## Path C: CI/CD

Both templates have an opt-in update run. Their default runs (Stages 0-7 and DR) are unchanged.

- **GitHub Actions** (`.github/workflows/deploy.yml`): run the workflow with `update_only: true`,
  `update_access: Private` and `apply: true`.
  - Job `update-preview` builds the release and previews it, then uploads the release as an artifact.
  - Job `update` waits for the approval on the environment `<environment>-gate-update`, then applies that
    same release.
  - Create the environment with required reviewers before the first run.
- **Azure DevOps** (`pipelines/azure-pipelines.yml`): queue with `updateOnly: true` and
  `updateAccess: Private`.
  - The `deploy` stage is skipped.
  - Stage `update` builds and previews. The deployment job then waits for the approvals on the environment
    `ccof-<environment>-update` and applies.
  - Add an *Approvals* check to that environment first.

For `Private`, the runner (`CCOF_RUNS_ON`) or agent pool (`agentPool`) must be self-hosted inside the VNet.
Microsoft-hosted runners reach only public apps.

## Required roles

| Who | Role | Scope | Why |
|---|---|---|---|
| Person, VM or pipeline identity | Website Contributor (or Contributor) | each CCOF Function App, both regions | deploy, sync triggers, read settings (to compare hashes) and the deployment record; `-TemporaryPublicAccess` also writes `config/web` and `publicNetworkAccess` |
| Same | Storage Blob Data Reader | the state container (CI/CD only) | pull `state.json` and the DR state |

No Graph permission, no Cosmos role and no role assignment are needed.

## Rollback

Every applied run is recorded in `.ccof-releases/history.json`. To go back to the release that was live
before:

```powershell
./infra/update/Update-Ccof.ps1 -ConfigPath ~/ccof/staged.config.json -DrConfigPath ~/ccof/dr.config.json -Access Private -Rollback          # preview
./infra/update/Update-Ccof.ps1 -ConfigPath ~/ccof/staged.config.json -DrConfigPath ~/ccof/dr.config.json -Access Private -Rollback -Apply
```

Or name any earlier release with `-Release .ccof-releases/<version>`. Release folders are kept until you
delete them.

In CI/CD the history lives only in the run's artifact. To roll back there, run the update again on the
earlier commit or tag.

A first run on a deployment has no earlier release, so `-Rollback` stops with `no_previous_release`. To
return to the code that was live before this tool was used, build that commit with Build-CcofRelease and
deploy it with `-Release`.

## Superseded pages

The per-app commands in these pages still work, but use this page instead:

- [ADMIN-UPDATE-FROM-VM.md](ADMIN-UPDATE-FROM-VM.md) Part B
- [ADMIN-SELF-SERVICE.md](ADMIN-SELF-SERVICE.md) sections 3-4
- the code-only reruns in [STAGED-DEPLOYMENT-V2.md](STAGED-DEPLOYMENT-V2.md),
  [DR-STANDBY-CLOUD-SHELL.md](DR-STANDBY-CLOUD-SHELL.md) and [DR-CLOUD-SHELL.md](DR-CLOUD-SHELL.md)

Initial deployments still use the stage driver.
