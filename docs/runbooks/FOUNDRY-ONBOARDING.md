# Onboard a new Foundry account in the admin console

This runbook matches the in-console guide on **Backends > Onboard Foundry account** (ADR 0040). It
lists who does what, the exact permission each step needs, and the fix for every error the screen can
show. Each fact cites the code that enforces it.

Onboarding adds an existing Foundry account to the gateway. It writes the APIM backend in every
region, the gateway descriptor and the backend registry entry. It does not route any project. A
project uses the account only after an editor selects it in the project's Settings.

The guide adds no Entra or Microsoft Graph permission. Every grant below is Azure RBAC on Azure
resources, or an existing console app role.

![Onboarding page, start](images/foundry-onboarding/1-start.png)

## Who needs what

| Who | Permission | Where | Source |
| --- | --- | --- | --- |
| The person using the console | App role `CCOF.Projects.Write` (or their object ID in `admin.editorIds`) | Admin console enterprise application | `admin/src/auth.ts:96-97`; `admin/src/backend-onboarding.ts:274` |
| Admin app managed identity | `Reader` (reads the account, its deployments and its role assignments) | The account, its resource group or its subscription | `admin/src/backend-onboarding-arm.ts:78-104` |
| Admin app managed identity | `Microsoft.ApiManagement/service/read`, `service/backends/read`, `service/backends/write` | Each regional APIM | `admin/src/backend-onboarding-arm.ts:106-120`; `admin/src/backend-onboarding.ts:81` |
| Admin app managed identity | Cosmos data role on the `backends` container (Stage 3, only when `admin.backendOnboarding` is true) | Cosmos account | `infra/staged/stage3-grants.bicep:38,181,186` |
| Each APIM managed identity | `Cognitive Services User` or `Azure AI User`, at the account or above it | The Foundry account | `admin/src/backend-onboarding.ts:70,206-224` |

**APIM role: CCOF admin routing publisher (recommended).** It grants APIM read, backends read and
backends write (`infra/staged/admin-routing-role.bicep`), and Publish routing needs it too.

- The permission owner creates the role definition once per APIM (ADMIN-SELF-SERVICE.md).
- Stage 3 assigns it to the admin identity on every APIM in `admin.gatewayResourceIds`
  (`infra/staged/admin-routing-grant.bicep`, called from `infra/staged/stage3-grants.bicep:104-111`).
- If an APIM is missing the role, list every regional APIM in `admin.gatewayResourceIds`, then
  preview and apply Stage 3. Under DR, also run the standby Grants phase.

```powershell
pwsh -NoProfile -File .\infra\staged\Invoke-StagedDeployment.ps1 -Stage 3 -ConfigPath .\.env.staged\staged.config.json          # preview
pwsh -NoProfile -File .\infra\staged\Invoke-StagedDeployment.ps1 -Stage 3 -ConfigPath .\.env.staged\staged.config.json -Apply   # after review
pwsh -NoProfile -File .\infra\dr\Invoke-DrStandby.ps1 -Phase Grants -ConfigPath .\.env.dr\dr.config.json                        # DR, preview first
```

Under DR, each region has its own admin app and managed identity. Both need the grants.

The `az` commands below are a fallback for when Stage 3 cannot be run. The role name carries a
per-APIM suffix, so the command looks the role up first.

```powershell
# Admin app identity (repeat for each region's admin app)
$admin = az functionapp identity show -g "<admin resource group>" -n "<admin function app>" --query principalId -o tsv
az role assignment create --assignee-object-id $admin --assignee-principal-type ServicePrincipal --role "Reader" --scope "<account, resource group or subscription ID>"
az role assignment list --assignee $admin --scope "<APIM resource ID>" --query "[].roleDefinitionName" -o tsv
$role = az role definition list --custom-role-only true --scope "<APIM resource ID>" --query "[?starts_with(roleName, 'CCOF admin routing publisher')].name | [0]" -o tsv
az role assignment create --assignee-object-id $admin --assignee-principal-type ServicePrincipal --role $role --scope "<APIM resource ID>"

# Each APIM identity on the account
$apim = az resource show --ids "<APIM resource ID>" --query identity.principalId -o tsv
az role assignment create --assignee-object-id $apim --assignee-principal-type ServicePrincipal --role "Cognitive Services User" --scope "<Foundry account resource ID>"
```

<details><summary>Legacy alternative: CCOF APIM Backend Writer</summary>

Older deployments may have the manual custom role "CCOF APIM Backend Writer" (ADMIN-OPERATIONS.md
section 7). It has the same three APIM actions. Use it only if that role already exists there:

```powershell
az role assignment create --assignee-object-id $admin --assignee-principal-type ServicePrincipal --role "CCOF APIM Backend Writer" --scope "<APIM resource ID>"
```

</details>

Role assignments take a few minutes to apply. Run Check again after that.

## Settings

The settings come from the staged config. Stage 5 writes them (`infra/staged/stage5-config.bicep:148-191`).

| Staged config key | App setting | Purpose |
| --- | --- | --- |
| `admin.backendOnboarding: true` | `ADMIN_BACKEND_ONBOARDING=true` | Turns the feature on. Any other value keeps it off; the routes return 404 and the button is hidden (`admin/src/backend-onboarding-arm.ts:34-36`). It must be a JSON boolean (`infra/staged/Staged.Application.ps1:87`). |
| `admin.gatewayResourceIds` | `ADMIN_GATEWAY_RESOURCE_IDS` | Every regional APIM that receives the backend. |
| `admin.discoveryScopes` | `ADMIN_DISCOVERY_SCOPES` | Resource groups or subscriptions where new accounts may live. |
| `admin.resourceIds` | `ADMIN_RESOURCE_IDS` | Optional: exact account IDs instead of scopes. |

If a setting is missing, the Backends page shows **setup needed** with the setting name
(`503 onboarding_misconfigured`, `admin/src/backend-onboarding-arm.ts:37-44`).

**Stage 5 overwrites the admin app's whole settings set.** A setting added by hand in the portal
and not in the config is removed. List the current names first, and move any hand-added value into
the config:

```powershell
az functionapp config appsettings list -g "<admin resource group>" -n "<admin function app>" --query "[].name" -o tsv
pwsh -NoProfile -File .\infra\staged\Invoke-StagedDeployment.ps1 -Stage 5 -ConfigPath .\.env.staged\staged.config.json          # preview
pwsh -NoProfile -File .\infra\staged\Invoke-StagedDeployment.ps1 -Stage 5 -ConfigPath .\.env.staged\staged.config.json -Apply   # after review
pwsh -NoProfile -File .\infra\dr\Invoke-DrStandby.ps1 -Phase Config -ConfigPath .\.env.dr\dr.config.json                        # DR, preview first
```

Run in this order: Stage 3, then Stage 5. Under DR, then run the standby Grants phase and the standby Config phase.

## Network

The account needs an **approved** private endpoint connection from each regional APIM subnet. Private
DNS (`privatelink.cognitiveservices.azure.com`) must also resolve from the APIM VNet. If public network
access is enabled and no endpoint is approved, Check shows a warning, not a failure
(`admin/src/backend-onboarding.ts:196-203`). ADMIN-OPERATIONS.md section 7A has the portal steps.

```powershell
az network private-endpoint-connection list --id "<Foundry account resource ID>" -o table
az network private-endpoint-connection approve --id "<connection ID>" --description "CCOF APIM"
```

## The screens

### 1. Before you start

This panel shows your console role, the APIM targets and allowed scopes (read from
`GET /api/v3/backend-onboarding`), and the Azure roles that Check verifies. Every item has
**How to fix** with copyable commands.

### 2. Account details

| Field | Rule |
| --- | --- |
| Foundry account resource ID | Full ARM ID. It must be in `admin.resourceIds` or under `admin.discoveryScopes`; otherwise the result is `403 resource_out_of_scope` (`admin/src/backend-onboarding.ts:158-164`). |
| Backend ID | Filled from the account name. Letters, digits, `-` and `_`, up to 80 characters. It must not start with `ccof-` and must not be `onboarding-claim`. It cannot be changed later. |
| Display name | Optional, up to 120 characters. |
| Deployments | Optional. Leave it blank to use every Succeeded deployment. |
| Inference geography | `global`, `us` or `eu`. Fallbacks must match their primary. |

### 3. Check (read only)

![Check with two failed rows](images/foundry-onboarding/3-check-failed.png)

| Row | Fails when | Fix |
| --- | --- | --- |
| Foundry account (`account_found`, L176-184) | The account does not exist, or it has no custom subdomain | Correct the ID: `az cognitiveservices account show --ids "<id>"` |
| Model deployments (`deployments`, L186-194) | A listed deployment is missing or not Succeeded, or there are none | `az cognitiveservices account deployment list -g "<rg>" -n "<name>" -o table` |
| Private network (`network`, L196-203) | Public access is disabled and no connection is approved | Approve the connection (see Network) |
| Gateway role on the account (`roles:<APIM>`, L206-224) | The APIM has no identity, or its identity lacks Cognitive Services User or Azure AI User at or above the account | Grant the role to the APIM identity (see Who needs what) |
| Backend ID is free (`id_free`, L226-243) | The ID is used for another URL in the registry, the descriptor, the reservation, or an APIM backend or pool | Choose another backend ID |
| Existing registry entry (`existing_entry`, warning) | An entry exists with different values | The entry is kept. Edit it in Registered backends. |
| Registry entry (`plan`) | The values would make an invalid entry | Correct the named values |

A row whose detail starts with "The console could not read Azure (403 …)" means the **admin app's
identity** cannot read. It does not mean the gateway lacks a role (`admin/src/backend-onboarding.ts:166-171`).
On `account_found` or `deployments`, grant Reader. On a `roles:` row or `id_free`, check the APIM
role on that APIM, and Reader on the account.

### 4. Onboard

Onboard runs Check again, then writes these steps in order: `apim:<each APIM>`, `descriptor`,
`registry`. Each step reports `created` or `exists`. A rerun with the same values finishes a partial
run and changes nothing that already exists (`admin/src/backend-onboarding.ts:296-360`).

| Code | Meaning | Fix |
| --- | --- | --- |
| `403 write_permission_required` | You are not an editor | Ask for the `CCOF.Projects.Write` app role |
| `403 resource_out_of_scope` | The account is not allowed | Add it to `admin.discoveryScopes` or `admin.resourceIds`, then rerun Stage 5 |
| `422 preflight_failed` | A Check row failed | Fix the row, then run Check again |
| `409 backend_id_conflict` | The ID belongs to another endpoint | Choose another backend ID |
| `422 invalid_onboarding_request` | Invalid values (for example `backendId:reserved`) | Correct the named field |
| `502 onboarding_incomplete` with `missingAction:Microsoft.ApiManagement/service/backends/write` | The admin identity cannot write that APIM (L344-354) | Rerun Stage 3 so the routing publisher role is assigned on that APIM (fallback: the `az` commands above), then run Onboard again with the same values |
| `503 backend_registry_not_configured` | No registry (`ADMIN_CONFIG_CONTAINER`, `admin/src/function-app.ts:45-51`) | Rerun Stage 3 and Stage 5 |
| `503 onboarding_misconfigured` | A setting is missing (`setting:<NAME>`) | Set the staged key and rerun Stage 5 |

### 5. Use it

![After Onboard](images/foundry-onboarding/5-onboarded.png)

1. Open the project. Go to **Settings > Foundry backend** and choose the new backend ID (`CCOF.Projects.Write`).
2. Optional: in **Settings > Backend failover**, add it as a fallback. It must use the same
   geography, and the primary needs an enabled circuit breaker.
3. In **Routing and Apply now**, use Publish routing or Apply now. Publish routing needs the routing
   publisher role on every APIM; without it the result is `routing_permission_required`. Apply now
   needs `admin.applyNow`. See ADMIN-SELF-SERVICE.md.
4. Verify that:
   - the backend is listed in Registered backends;
   - the audit log has the operation `v3/backend-onboarding`;
   - a test request through the project's gateway key succeeds.

The page also works on narrow screens:
[narrow view](images/foundry-onboarding/3-check-failed-narrow.png).
