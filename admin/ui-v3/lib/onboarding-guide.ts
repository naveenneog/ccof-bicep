// ADR 0040: the in-console guide for onboarding a Foundry account. Pure data: for every preflight check,
// refusal code and prerequisite it states who must act, what permission is involved and the exact commands,
// prefilled with the IDs the console already knows. It never asks for an Entra or Graph permission; the
// facts are cited in docs/runbooks/FOUNDRY-ONBOARDING.md.

export interface GuideCommand { label: string; text: string }
export interface GuideLegacy { note: string; commands: GuideCommand[] }
export interface GuideFix { title: string; who: string; fix: string; commands: GuideCommand[]; legacy?: GuideLegacy }
export interface GuideContext { accountId: string; targets: string[]; discoveryScopes: string[]; resourceIds: string[] }
export interface GuideCheck { id: string; status: "pass" | "warn" | "fail"; detail: string }
export interface Prerequisite extends GuideFix { id: string; status: "pass" | "fail" | "check"; detail: string }
export type GuideStep = "details" | "check" | "onboard" | "use";

const READ_FAILURE = "The console could not read Azure (";
const ACCOUNT_PLACEHOLDER = "<Foundry account resource ID>";
const nameOf = (id: string) => id.replace(/\/+$/, "").split("/").pop() || id;
const q = (v: string) => `"${v}"`;

function accountParts(id: string): { rg: string; name: string } {
  const parts = id.split("/");
  return parts.length >= 9 ? { rg: parts[4], name: parts[8] } : { rg: "<account resource group>", name: "<account name>" };
}

// Reader at the narrowest scope that already lets the console see the account: its discovery scope, else the account.
function readerScope(ctx: GuideContext): string {
  const id = ctx.accountId.toLowerCase();
  return ctx.discoveryScopes.find((s) => id.startsWith(`${s.toLowerCase().replace(/\/+$/, "")}/`)) ?? (ctx.accountId || ACCOUNT_PLACEHOLDER);
}

const ADMIN_PRINCIPAL: GuideCommand = {
  label: "Find the admin app's managed identity (run once per region under DR)",
  text: `$admin = az functionapp identity show -g "<admin resource group>" -n "<admin function app>" --query principalId -o tsv`,
};
const STAGE5: GuideCommand[] = [
  { label: "List the admin app's current settings first; Stage 5 removes any setting added by hand that is not in the config", text: `az functionapp config appsettings list -g "<admin resource group>" -n "<admin function app>" --query "[].name" -o tsv` },
  { label: "Preview Stage 5, review, then rerun with -Apply", text: `pwsh -NoProfile -File .\\infra\\staged\\Invoke-StagedDeployment.ps1 -Stage 5 -ConfigPath .\\.env.staged\\staged.config.json` },
  { label: "Under DR, also preview (then -Apply) the standby Config phase", text: `pwsh -NoProfile -File .\\infra\\dr\\Invoke-DrStandby.ps1 -Phase Config -ConfigPath .\\.env.dr\\dr.config.json` },
];
const STAGE3: GuideCommand[] = [
  { label: "Preview Stage 3 grants, review, then rerun with -Apply", text: `pwsh -NoProfile -File .\\infra\\staged\\Invoke-StagedDeployment.ps1 -Stage 3 -ConfigPath .\\.env.staged\\staged.config.json` },
  { label: "Under DR, also preview (then -Apply) the standby Grants phase", text: `pwsh -NoProfile -File .\\infra\\dr\\Invoke-DrStandby.ps1 -Phase Grants -ConfigPath .\\.env.dr\\dr.config.json` },
];
const STAGE5_WARNING = "Stage 5 writes the admin app's whole settings set, so it removes a setting that was added by hand and is not in the config file. Put values in the config, never only in the portal.";

function readerCommands(ctx: GuideContext): GuideCommand[] {
  return [ADMIN_PRINCIPAL, {
    label: "Grant Reader on the account, its resource group or its subscription (read account, deployments and role assignments)",
    text: `az role assignment create --assignee-object-id $admin --assignee-principal-type ServicePrincipal --role "Reader" --scope ${q(readerScope(ctx))}`,
  }];
}

// Stage 3 assigns the routing publisher role (admin-routing-grant.bicep), so rerunning it comes first;
// the az commands are a fallback. The role name carries a per-APIM suffix (admin-routing-role.bicep).
function apimWriterCommands(apimIds: string[]): GuideCommand[] {
  return [...STAGE3, ADMIN_PRINCIPAL,
    ...apimIds.map((apim) => ({ label: `Fallback: see the admin identity's roles on ${nameOf(apim)}`, text: `az role assignment list --assignee $admin --scope ${q(apim)} --query "[].roleDefinitionName" -o tsv` })),
    ...apimIds.map((apim) => ({
      label: `Fallback: assign the CCOF admin routing publisher role on ${nameOf(apim)} (the definition must exist; see ADMIN-SELF-SERVICE)`,
      text: `$role = az role definition list --custom-role-only true --scope ${q(apim)} --query "[?starts_with(roleName, 'CCOF admin routing publisher')].name | [0]" -o tsv\naz role assignment create --assignee-object-id $admin --assignee-principal-type ServicePrincipal --role $role --scope ${q(apim)}`,
    }))];
}

function apimWriterLegacy(apimIds: string[]): GuideLegacy {
  return {
    note: "Older deployments may use the manual CCOF APIM Backend Writer custom role (ADMIN-OPERATIONS section 7) instead. Use it only if that role already exists there.",
    commands: apimIds.map((apim) => ({
      label: `Legacy: grant CCOF APIM Backend Writer on ${nameOf(apim)}`,
      text: `az role assignment create --assignee-object-id $admin --assignee-principal-type ServicePrincipal --role "CCOF APIM Backend Writer" --scope ${q(apim)}`,
    })),
  };
}

const ADMIN_APIM_WHO = "Deployment owner: the admin app's managed identity needs the CCOF admin routing publisher role on each APIM (APIM read, backends read and write).";
const APIM_ROLE_FIX = "The admin app's identity needs the CCOF admin routing publisher role on this APIM. Stage 3 assigns it on every APIM listed in admin.gatewayResourceIds once the role definition exists (infra/staged/admin-routing-role.bicep, one-time setup). List every regional APIM there and rerun Stage 3; under DR, also run the standby Grants phase. The az commands are a fallback. Allow a few minutes for Azure RBAC to apply, then run Check again.";

export function isReadFailure(detail: string): boolean { return detail.startsWith(READ_FAILURE); }

const TITLES: Record<string, string> = {
  account_found: "Foundry account", deployments: "Model deployments", network: "Private network",
  id_free: "Backend ID is free", existing_entry: "Existing registry entry", plan: "Registry entry",
};
export function checkTitle(id: string): string {
  return id.startsWith("roles:") ? `Gateway role on the account (${nameOf(id.slice(6))})` : TITLES[id] ?? id;
}

export function checkGuide(check: GuideCheck, ctx: GuideContext): GuideFix | null {
  if (check.status === "pass") return null;
  const title = checkTitle(check.id);
  const account = ctx.accountId || ACCOUNT_PLACEHOLDER;
  const { rg, name } = accountParts(ctx.accountId);
  if (isReadFailure(check.detail)) {
    if (check.id.startsWith("roles:")) {
      const apim = check.id.slice(6);
      return { title, who: `Azure role owner: the admin app's managed identity must read ${nameOf(apim)} and the account's role assignments.`,
        fix: `The console could not read ${nameOf(apim)} or the account's role assignments. ${APIM_ROLE_FIX} Also confirm Reader on the account.`,
        commands: [...apimWriterCommands([apim]), readerCommands(ctx)[1]], legacy: apimWriterLegacy([apim]) };
    }
    if (check.id === "id_free") {
      return { title, who: "Platform team: admin identity APIM read role on each APIM, and the Stage 3 Cosmos role on the backends container.",
        fix: `The console could not read the APIM backends or the backend registry. ${APIM_ROLE_FIX} If admin.backendOnboarding was turned on after Stage 3 last ran, rerun Stage 3 so the admin identity can write the Cosmos backends container.`,
        commands: apimWriterCommands(ctx.targets), legacy: apimWriterLegacy(ctx.targets) };
    }
    return { title, who: "Azure role owner on the account, its resource group or subscription: grant the admin app's managed identity Reader.",
      fix: "The admin app's managed identity cannot read the account. Grant it Reader on the account (or on the resource group or subscription that holds new accounts). Under DR, grant both regional admin apps. Allow a few minutes for Azure RBAC to apply, then run Check again.",
      commands: readerCommands(ctx) };
  }
  switch (check.id) {
    case "account_found":
      return { title, who: "Foundry account owner.",
        fix: "Check the resource ID (Azure portal: the account's Overview > JSON View > Resource ID). An account without a custom subdomain has no Foundry endpoint; set one in Azure (it cannot be changed later).",
        commands: [{ label: "Show the account and its subdomain", text: `az cognitiveservices account show --ids ${q(account)} --query "{name:name, subdomain:properties.customSubDomainName}" -o table` }] };
    case "deployments":
      return { title, who: "Foundry account owner: deploy the models.",
        fix: "Every deployment you list must exist and be Succeeded. Leave Deployments blank to use every succeeded deployment, or create the missing ones in Foundry, then run Check again.",
        commands: [{ label: "List deployments and their state", text: `az cognitiveservices account deployment list -g ${q(rg)} -n ${q(name)} --query "[].{name:name, state:properties.provisioningState}" -o table` }] };
    case "network":
      return { title, who: "Network owner of the account: approve the private endpoint from each regional APIM subnet.",
        fix: check.status === "warn"
          ? "The gateway reaches this account over public network access. This works, but production accounts should use an approved private endpoint with private DNS resolvable from the APIM VNet."
          : "Approve the pending private endpoint connection for each regional APIM subnet, and make sure the private DNS zone privatelink.cognitiveservices.azure.com resolves from the APIM VNet. Then run Check again.",
        commands: [
          { label: "List private endpoint connections and their state", text: `az network private-endpoint-connection list --id ${q(account)} --query "[].{id:id, state:properties.privateLinkServiceConnectionState.status}" -o table` },
          { label: "Approve one connection (use the ID from the list)", text: `az network private-endpoint-connection approve --id "<connection ID>" --description "CCOF APIM"` },
        ] };
    case "id_free":
      return { title, who: "Console editor.",
        fix: "This backend ID already points at another endpoint (or is an APIM pool). Pick another backend ID. A pool or another backend is never overwritten.",
        commands: ctx.targets.map((apim) => { const p = accountParts(apim); return { label: `Inspect the backend in ${nameOf(apim)}`, text: `az apim backend show -g ${q(p.rg)} --service-name ${q(p.name)} --backend-id "<backend ID>"` }; }) };
    case "existing_entry":
      return { title, who: "Console editor.", fix: "The registry entry already exists and is kept as it is. Onboarding still finishes the missing steps. To change the entry, edit it in the Registered backends list.", commands: [] };
    case "plan":
      return { title, who: "Console editor.", fix: "Fix the values named in the detail (deployments, display name or geography) and run Check again.", commands: [] };
    default: {
      if (!check.id.startsWith("roles:")) return { title, who: "Platform team.", fix: check.detail, commands: [] };
      const apim = check.id.slice(6);
      if (/managed identity/.test(check.detail)) {
        return { title, who: "APIM owner.", fix: `${nameOf(apim)} has no system-assigned managed identity. The CCOF gateway deployment turns it on; check the APIM before onboarding.`,
          commands: [{ label: "Show the APIM identity", text: `az resource show --ids ${q(apim)} --query identity -o json` }] };
      }
      return { title, who: "Azure role owner on the account: grant the APIM's managed identity Cognitive Services User (or Azure AI User) on the account or above it.",
        fix: `The ${nameOf(apim)} gateway cannot call this account yet. Grant its managed identity Cognitive Services User on the account. Allow a few minutes for Azure RBAC to apply, then run Check again.`,
        commands: [
          { label: `Find ${nameOf(apim)}'s managed identity`, text: `$apim = az resource show --ids ${q(apim)} --query identity.principalId -o tsv` },
          { label: "Grant Cognitive Services User on the account", text: `az role assignment create --assignee-object-id $apim --assignee-principal-type ServicePrincipal --role "Cognitive Services User" --scope ${q(account)}` },
        ] };
    }
  }
}

const SETTING_KEYS: Record<string, string> = {
  ADMIN_GATEWAY_RESOURCE_IDS: "admin.gatewayResourceIds (every regional APIM resource ID)",
  ADMIN_RESOURCE_IDS: "admin.discoveryScopes (resource groups or subscriptions where new accounts live) or admin.resourceIds (exact account IDs)",
  COSMOS_ENDPOINT: "the Cosmos settings Stage 5 writes (COSMOS_ENDPOINT comes from the Stage 2 data deployment)",
};

export function errorGuide(err: { status: number; code: string; problems?: string[] }, ctx: GuideContext): GuideFix | null {
  const problems = err.problems ?? [];
  switch (err.code) {
    case "route_not_found":
      return { title: "Onboarding is off", who: "Deployment owner.", fix: `Set admin.backendOnboarding to true in the staged config, then run Stage 3 and Stage 5. ${STAGE5_WARNING}`, commands: [...STAGE3, ...STAGE5] };
    case "onboarding_misconfigured": {
      const settings = problems.filter((p) => p.startsWith("setting:")).map((p) => p.slice(8));
      const keys = (settings.length ? settings : Object.keys(SETTING_KEYS)).map((s) => `${s}: set ${SETTING_KEYS[s] ?? s}`);
      return { title: "Onboarding settings are incomplete", who: "Deployment owner.", fix: `${keys.join(". ")}. Then rerun Stage 5. ${STAGE5_WARNING}`, commands: STAGE5 };
    }
    case "write_permission_required":
      return { title: "Editor role needed", who: "Enterprise application owner of the admin console.",
        fix: "Onboarding needs the console's CCOF.Projects.Write app role (or your object ID in admin.editorIds). Ask the owner of the admin console's Enterprise application to assign the existing role: Enterprise applications > the admin app > Users and groups > Add assignment. No new permission is created.", commands: [] };
    case "backend_registry_not_configured":
      return { title: "Backend registry not configured", who: "Deployment owner.",
        fix: "The admin app has no backend registry (ADMIN_CONFIG_CONTAINER and its Cosmos role). Rerun Stage 3 (grants) and Stage 5 (settings).", commands: [...STAGE3, ...STAGE5] };
    case "resource_out_of_scope":
      return { title: "Account not allowed", who: "Deployment owner.",
        fix: `The console only onboards accounts listed in admin.resourceIds or inside admin.discoveryScopes. Add the account (or its resource group) to the staged config and rerun Stage 5. The admin identity also needs Reader there. ${STAGE5_WARNING}`,
        commands: [...STAGE5, ...readerCommands(ctx)] };
    case "preflight_failed":
      return { title: "Check did not pass", who: "See each failed row.", fix: "Onboard runs Check again first. Fix each failed row below, then run Check again.", commands: [] };
    case "backend_id_conflict":
      return { title: "Backend ID already used", who: "Console editor.", fix: "This backend ID is used for another endpoint. Choose another backend ID and run Check again.", commands: [] };
    case "invalid_onboarding_request":
      return { title: "Invalid values", who: "Console editor.",
        fix: problems.includes("backendId:reserved") ? "The backend ID onboarding-claim is reserved. Choose another backend ID." : `Correct these values: ${problems.join(", ") || "see the form"}.`, commands: [] };
    case "onboarding_incomplete": {
      const step = problems.find((p) => p.startsWith("failedStep:"))?.slice(11) ?? "";
      const apim = step.startsWith("apim:") ? step.slice(5) : "";
      const denied = problems.some((p) => p.startsWith("missingAction:")) || (apim && problems.includes("upstreamStatus:403"));
      if (apim && denied) {
        return { title: `APIM write refused on ${nameOf(apim)}`, who: ADMIN_APIM_WHO,
          fix: `The admin identity is missing Microsoft.ApiManagement/service/backends/write on ${nameOf(apim)}. ${APIM_ROLE_FIX.replace("run Check again", "run Onboard again")} Steps already done are kept; rerun Onboard with the same values to finish.`,
          commands: apimWriterCommands([apim]), legacy: apimWriterLegacy([apim]) };
      }
      return { title: "Onboarding stopped part way", who: "Console editor.", fix: `Failed step: ${step || "unknown"}. Steps already done are kept. Run Onboard again with the same values to finish the rest.`, commands: [] };
    }
    default:
      return null;
  }
}

export function prerequisites(info: { canWrite: boolean; targets: string[]; discoveryScopes: string[]; resourceIds: string[] }): Prerequisite[] {
  const ctx: GuideContext = { accountId: "", targets: info.targets, discoveryScopes: info.discoveryScopes, resourceIds: info.resourceIds };
  const where = [...info.discoveryScopes.map((s) => nameOf(s)), ...info.resourceIds.filter((r) => /\/accounts\//i.test(r)).map(nameOf)];
  return [
    { id: "console_role", status: info.canWrite ? "pass" : "fail",
      detail: info.canWrite ? "You are a console editor (CCOF.Projects.Write)." : "Onboarding needs the CCOF.Projects.Write app role.",
      ...errorGuide({ status: 403, code: "write_permission_required" }, ctx)!, title: "Your console role" },
    { id: "settings", title: "Onboarding settings", status: "pass",
      detail: `On. APIM targets: ${info.targets.map(nameOf).join(", ")}. Allowed accounts: ${where.join(", ") || "none"}.`,
      who: "Deployment owner.", fix: `Settings come from the staged config: admin.backendOnboarding, admin.gatewayResourceIds, admin.discoveryScopes or admin.resourceIds. To allow another resource group, add it and rerun Stage 5. ${STAGE5_WARNING}`, commands: STAGE5 },
    { id: "admin_roles", title: "Admin app's Azure roles", status: "check",
      detail: "Checked by Check: Reader on the account (or its resource group or subscription) and APIM backend write on each APIM.",
      who: ADMIN_APIM_WHO, fix: `Grant once per deployment, to both regional admin apps under DR. ${APIM_ROLE_FIX}`,
      commands: [...STAGE3, ...readerCommands(ctx), ...apimWriterCommands(info.targets).slice(STAGE3.length + 1)], legacy: apimWriterLegacy(info.targets) },
    { id: "account_ready", title: "Account ready in Azure", status: "check",
      detail: "Checked by Check: model deployments Succeeded, private endpoint approved, and Cognitive Services User for each APIM identity.",
      who: "Foundry account and network owners.", fix: "Create the Claude deployments, approve the private endpoint from each regional APIM subnet, and grant each APIM's managed identity Cognitive Services User on the account.",
      commands: info.targets.flatMap((apim) => checkGuide({ id: `roles:${apim}`, status: "fail", detail: "" }, ctx)!.commands) },
  ];
}

export function guideStep(s: { valid: boolean; checked: { ok: boolean } | null; done: boolean }): GuideStep {
  if (s.done) return "use";
  if (!s.valid) return "details";
  return s.checked?.ok ? "onboard" : "check";
}

// Backends page entry point. A 404 (ADMIN_BACKEND_ONBOARDING not "true", the default) shows nothing, as before.
export function entryPoint(error: { status: number; code: string } | null, info: { enabled?: boolean; editable?: boolean } | null, canEdit: boolean): "hidden" | "button" | "setup" | "notice" {
  if (!canEdit) return "hidden";
  if (error) return error.status === 404 ? "hidden" : error.code === "onboarding_misconfigured" ? "setup" : "notice";
  return info?.enabled && info.editable ? "button" : "hidden";
}
