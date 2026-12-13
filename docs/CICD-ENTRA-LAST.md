# CI/CD with the Entra grants last

> **Code-only updates:** run the templates with `update_only: true` (GitHub) or `updateOnly: true` (Azure DevOps); see [UPDATE.md](runbooks/UPDATE.md) Path C. Defaults are unchanged.

**Verdict: feasible.** With `entra.deferGrants: true`, a pipeline identity that has no Microsoft Graph
permission and no Entra role runs Stages 0-7 and DR region B. No stage stops for Entra. The admin
consent, app role assignments and Graph permission grants become one final step, run by the customer's
Entra admin. The pipeline then validates them. Users cannot use the service until that step is done.

Before this change, the pipeline failed at Stage 0 (`/me` and group reads,
[Staged.Resources.ps1:70-73](../infra/staged/Staged.Resources.ps1)) and at Stage 4 (registration
checks or updates through Graph). Stage 7 also needed a delegated Graph token for its first snapshot.

## Stage by stage

| Stage | Graph / Entra use | With `deferGrants` |
|---|---|---|
| 0 preflight | `/me` and group reads ([Staged.Resources.ps1:61-78](../infra/staged/Staged.Resources.ps1)) | Skipped. The group IDs are only format-checked (L62-67). |
| 1 resources, 2 schema | none | unchanged |
| 3 runtime grants | Azure RBAC and Cosmos data-plane roles only ([Staged.Resources.ps1:581](../infra/staged/Staged.Resources.ps1)). No Graph. | Unchanged. Needs *Role Based Access Control Administrator* on the RG, not an Entra role. |
| 4 Entra | Registration checks or updates and SP creation ([Staged.Entra.ps1:109-113](../infra/staged/Staged.Entra.ps1)) | Records the existing app IDs with `verification: deferred` and a checklist (L63-103). No Graph call. |
| 5 configuration | Reads Stage 4 outputs (dependency, [Staged.Common.ps1:372-380](../infra/staged/Staged.Common.ps1)) | unchanged |
| 6 network | none | unchanged |
| 7 code and data | Delegated group snapshot ([Staged.Application.ps1:148-213](../infra/staged/Staged.Application.ps1)) | No snapshot. The sync timer reads the groups once the grant exists (L151, L212). |
| 8 acceptance | Pilot user's token | Run after the Entra step, as a user. |
| DR prerequisites | Reads the app registrations if `entra` is set ([Invoke-DrPrerequisites.ps1:200-213](../infra/dr/Invoke-DrPrerequisites.ps1)) | Omit `entra` from the DR configuration. |
| DR admin redirects | SPA redirect patch ([DrStandby.psm1:438-449](../infra/dr/DrStandby.psm1)) | Handed to the Entra step. |

Validation ([Staged.Common.ps1:166-170, 665-678](../infra/staged/Staged.Common.ps1)) refuses `deferGrants` in these cases:
- Application IDs are missing.
- `sync.mode` is not `application-permission`.
- Group members or `@me` editors are configured.

Toggling the flag changes the Stage 4 and 7 input hash ([Staged.Common.ps1:450-471](../infra/staged/Staged.Common.ps1)), which reruns Stages 4, 5 and 7. Keep it `true`. The final step never edits the configuration.

## Inactive until the Entra admin finishes

- **No enterprise application (service principal):** users cannot get gateway or resolver tokens, so Claude Code sign-in fails.
- **Sync without `GroupMember.Read.All` and `User.Read.All`:** no group is read and nobody is entitled. The resolver answers 503 `entitlement_unavailable` ([src/resolver/http-handler.ts:155](../src/resolver/http-handler.ts)).
- **Admin console without role assignments:** nobody has the Reader or Operator roles. Admin user names and group search stay off. Those are optional, through `ADMIN_GRAPH_ENABLED` and `ADMIN_USER_NAMES_ENABLED` ([Staged.Entra.ps1:271](../infra/staged/Staged.Entra.ps1)).
- **Region B:** its admin redirect URIs and its sync principal's Graph grant are both missing.

## The final step

`pwsh infra/staged/Invoke-EntraFinalize.ps1 -ConfigPath <cfg> -StateDirectory <state> [-StandbyStateDirectory <dr state>] -OutputPath entra-steps.md`
writes the exact commands from the recorded state, as Markdown and JSON, with no Graph call. The steps are:

1. `enterprise-applications`
2. `registration-settings`
3. `admin-redirects` (region A and B)
4. `admin-assignment-required`
5. `admin-role-assignments`
6. `sync-graph-permissions` (`infra/quickstart/Grant-SyncGraphPermissions.ps1`, both regions)
7. optional `admin-graph-permissions`
8. `group-members`
9. `sync-timer`

`-Validate` checks every step through read-only Graph, writes `entra-finalize.json`, and exits 1 while anything is pending.

## Checkpoints between pipeline runs

[Invoke-StagedPipeline.ps1](../infra/staged/Invoke-StagedPipeline.ps1) runs each pending stage as a child process and skips any stage whose record is still valid (`Get-StgStage`: same configuration and dependency hashes).

Between runs, `-StateUrl https://<account>.blob.core.windows.net/<container>/<env>` pulls `state.json` before the stages and pushes it after every stage, including a failed one. It uses Entra ID auth, refuses SAS tokens, and needs *Storage Blob Data Contributor*. `-SyncOnly pull|push` moves the DR standby state.

A rerun resumes at the first stage that is not verified. A changed stage reruns together with its dependents.

## Templates

- [.github/workflows/deploy.yml](../.github/workflows/deploy.yml): OIDC `azure/login` with one federated credential per environment.
- [pipelines/azure-pipelines.yml](../pipelines/azure-pipelines.yml): workload-identity service connection with `ManualValidation@1`.

Both templates follow the same job order:
1. Stage 0
2. Stages 1-2
3. Gate: role assignments
4. Stage 3
5. Stages 4-5
6. Gate: network ready
7. Stages 6-7
8. DR phases
9. `entra-steps` artifact
10. Gate: Entra admin done
11. Post-grant `-Validate`

Stage 8 is then run by a pilot user. Each template allows one run at a time per environment.

**DR region B:** run the pipeline once without apply before the first apply. The DR job previews Data (the Cosmos region and throughput plan, saved as `cosmos-throughput-preview.json` under `<state URL>/dr`) and stops at the first phase not yet applied. The apply run refuses Data with `cosmos_preview_required` if no preview was saved, and with `cosmos_preview_stale` if the account changed since. The GitHub DR job sets `AZURE_CONFIG_DIR` itself; the DR scripts refuse to run without it outside Cloud Shell. Shells (new public APIM, and public Function Apps when `functionsPublicNetworkAccess` is `Enabled`) and Network (private endpoints, DNS records, subnets) stop on apply until approved. After sign-off, set `CCOF_DR_APPROVALS` (GitHub) or `ccofDrApprovals` (Azure DevOps), e.g. `PublicApimBootstrap,PublicFunctionAccess,PrivateNetworkChanges`.

**Private endpoints** (Functions with public access disabled, private Cosmos, Stage 6-7 and DR Network/Code) need a self-hosted runner or agent inside the VNet, or a peered one. Hosted runners work only for public endpoints. The state storage account needs a blob private endpoint the runner can reach if policy disables its public access.

## TLS 1.3 (PROD)

| Service | Finding | Setting |
|---|---|---|
| Functions / App Service | `minTlsVersion` 1.3 is supported ([overview-tls](https://learn.microsoft.com/azure/app-service/overview-tls)) | `stage1.minTlsVersion: '1.3'` sets every Function App in regions A and B. `scmMinTlsVersion` (Kudu/deployment endpoint) stays 1.2: it is not changed by this setting. |
| APIM | Client TLS 1.3 is on by default. Backend TLS 1.3 can be enabled ([protocols and ciphers](https://learn.microsoft.com/azure/api-management/api-management-howto-manage-protocols-ciphers)). | `stage1.apimBackendTls13: true` sets `...Gateway.Security.Backend.Protocols.Tls13`. The key is not in the 2024-05-01 REST reference, but ARM accepted it on an existing StandardV2 APIM and read it back as `True` (InfySim rehearsal, 2026-12-13). |
| Front Door | TLS 1.3 is always on. The minimum TLS policy covers custom domains only ([end-to-end TLS](https://learn.microsoft.com/azure/frontdoor/end-to-end-tls)). | No change: the DR profile uses `*.azurefd.net`. |

The defaults are unchanged. Stage 1 is create-only, so set these before the first deployment.

## Risks

- The APIM backend Tls13 key is accepted on StandardV2 but not documented in the REST reference. Read it back after Stage 1.
- Stages 5 and 7 and the DR Code phase run `npx tsc`: the runner must run `npm ci` at the repository root first (both templates do). Without it npx fetches an unrelated `tsc` package and Stage 5 fails with `build_failed`.
- A Stage 5 rerun rewrites app settings, so the optional admin Graph flags must also be set in the configuration.
- The sync timer fails or logs until the Graph grant exists. This is expected.
- The blob state has no lease. One-run-per-environment concurrency is the only guard.
