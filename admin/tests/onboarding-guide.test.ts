// ADR 0040: the in-console Foundry onboarding guide (admin/ui-v3/lib/onboarding-guide.ts). Every check ID
// and refusal the onboarding API can return maps to a fix with the permission it needs and copyable commands.
import { test } from "node:test";
import assert from "node:assert/strict";
import { checkGuide, checkTitle, entryPoint, errorGuide, guideStep, isReadFailure, prerequisites } from "../ui-v3/lib/onboarding-guide.ts";
import { handleV3Request } from "../src/v3.ts";
import { QueryCache } from "../src/chargeback.ts";
import { createMemoryChangeLog } from "../src/change-log.ts";
import { createMemoryRegistryStore } from "../src/backend-routing.ts";
import { createMemoryDescriptorStore } from "../src/backend-onboarding.ts";
import { createOnboardingDependencies } from "../src/backend-onboarding-arm.ts";
import type { OnboardingProvider } from "../src/backend-onboarding.ts";
import { ProviderError } from "../src/operations.ts";

const SUB = "00000000-0000-4000-8000-0000000000a1";
const ACCOUNT = `/subscriptions/${SUB}/resourceGroups/rg-ai/providers/Microsoft.CognitiveServices/accounts/foundry-team02`;
const APIM_A = "/subscriptions/00000000-0000-4000-8000-0000000000a2/resourceGroups/stg/providers/Microsoft.ApiManagement/service/apim-eus2";
const APIM_B = "/subscriptions/00000000-0000-4000-8000-0000000000a2/resourceGroups/stg/providers/Microsoft.ApiManagement/service/apim-cus";
const ctx = { accountId: ACCOUNT, targets: [APIM_A, APIM_B], discoveryScopes: [`/subscriptions/${SUB}/resourceGroups/rg-ai`], resourceIds: [] };
const allText = (g: { commands: { text: string }[] } | null) => (g?.commands ?? []).map((c) => c.text).join("\n");
const CHECK_IDS = ["account_found", "deployments", "network", `roles:${APIM_A}`, "id_free", "existing_entry", "plan"];

test("every preflight check has a readable title, including one row per APIM", () => {
  for (const id of CHECK_IDS) assert.ok(!checkTitle(id).includes("_") && !checkTitle(id).startsWith("roles:"), id);
  assert.equal(checkTitle(`roles:${APIM_B}`), "Gateway role on the account (apim-cus)");
});

test("a passing check needs no fix; every failing or warning check names the permission and a fix", () => {
  assert.equal(checkGuide({ id: "account_found", status: "pass", detail: "https://x" }, ctx), null);
  for (const id of CHECK_IDS) {
    for (const status of ["fail", "warn"] as const) {
      const g = checkGuide({ id, status, detail: "something" }, ctx);
      assert.ok(g, `${id} ${status}`);
      assert.ok(g.fix.length > 20, `${id} fix`);
      assert.ok(g.who.length > 0, `${id} who`);
    }
  }
});

test("a missing gateway role prefills the APIM, the account and the inference role", () => {
  const g = checkGuide({ id: `roles:${APIM_B}`, status: "fail", detail: "Grant Cognitive Services User on the account to apim-cus's identity 0000." }, ctx)!;
  const text = allText(g);
  assert.match(text, new RegExp(`az resource show --ids "${APIM_B}" --query identity.principalId -o tsv`));
  assert.match(text, /--role "Cognitive Services User" --scope "\/subscriptions\/.*\/accounts\/foundry-team02"/);
  assert.doesNotMatch(text, /apim-eus2/);
});

test("a private network failure gives the list and approve commands for the account", () => {
  const text = allText(checkGuide({ id: "network", status: "fail", detail: "Public access is disabled and no private endpoint connection is approved (Pending)." }, ctx));
  assert.match(text, new RegExp(`az network private-endpoint-connection list --id "${ACCOUNT}"`));
  assert.match(text, /az network private-endpoint-connection approve --id "<connection ID>"/);
});

test("a deployments failure lists the account's deployments by resource group and name", () => {
  const text = allText(checkGuide({ id: "deployments", status: "fail", detail: "Not deployed or not succeeded: x." }, ctx));
  assert.match(text, /az cognitiveservices account deployment list -g "rg-ai" -n "foundry-team02"/);
});

// Real server output: the admin identity cannot read the account (ARM 403).
async function serverPreflight(fail: { account?: number; apim?: number }) {
  const provider: OnboardingProvider = {
    async account(id) { if (fail.account) throw new ProviderError(fail.account, `upstream_${fail.account}`); return { id, customSubDomainName: "foundry-team02", publicNetworkAccess: "Disabled", privateEndpointStatuses: ["Approved"] }; },
    async deployments() { return [{ name: "claude-sonnet-4-5", provisioningState: "Succeeded" }]; },
    async apimPrincipal(apimId) { if (fail.apim && apimId === APIM_B) throw new ProviderError(fail.apim, `upstream_${fail.apim}`); return "00000000-0000-4000-8000-0000000000f1"; },
    async roleAssignments() { return [{ roleDefinitionId: "/x/roleDefinitions/a97b65f3-24c7-4388-baec-2e87135dc908", scope: ACCOUNT }]; },
    async apimBackend() { return null; },
    async putApimBackend() { },
  };
  const r = await handleV3Request({ method: "POST", path: "/api/v3/backend-onboarding/preflight", headers: () => "editor", body: JSON.stringify({ backendId: "foundry-team02", foundryResourceId: ACCOUNT }) }, {
    authenticate: async () => ({ oid: "00000000-0000-4000-8000-0000000000e1", canWrite: true }), now: () => new Date("2026-12-13T10:00:00Z"), newId: () => "req-1", log: () => {},
    projects: null, catalogStore: null, changeLog: createMemoryChangeLog(), registry: createMemoryRegistryStore(), defaultCatalog: null, env: {}, sources: null, cache: new QueryCache(),
    operations: {} as never, onboarding: { provider, descriptors: createMemoryDescriptorStore(), targets: [APIM_A, APIM_B], resourceIds: [], discoveryScopes: ctx.discoveryScopes },
  } as never);
  return (r.jsonBody as { checks: { id: string; status: "pass" | "warn" | "fail"; detail: string }[] }).checks;
}

test("a read failure from the real preflight points at the admin identity's Reader role, not the gateway", async () => {
  const [row] = await serverPreflight({ account: 403 });
  assert.equal(row.id, "account_found");
  assert.ok(isReadFailure(row.detail));
  const g = checkGuide(row, ctx)!;
  assert.match(g.who, /admin/i);
  assert.match(allText(g), /--role "Reader" --scope "\/subscriptions\/00000000-0000-4000-8000-0000000000a1\/resourceGroups\/rg-ai"/);
  assert.match(allText(g), /az functionapp identity show/);
});

test("a read failure on one APIM row points at the admin identity's APIM read role on that APIM", async () => {
  const row = (await serverPreflight({ apim: 403 })).find((c) => c.id === `roles:${APIM_B}`)!;
  assert.equal(row.status, "fail");
  assert.ok(isReadFailure(row.detail));
  const text = allText(checkGuide(row, ctx));
  assert.match(text, new RegExp(`--scope "${APIM_B}"`));
  assert.doesNotMatch(text, /Cognitive Services User/);
  assert.ok(!isReadFailure("Grant Cognitive Services User on the account to apim-cus's identity x."));
});

test("APIM write fix: Stage 3 routing publisher first, az fallback, Backend Writer only as legacy", () => {
  const apim = errorGuide({ status: 502, code: "onboarding_incomplete", problems: [`failedStep:apim:${APIM_B}`, "upstreamStatus:403", "missingAction:Microsoft.ApiManagement/service/backends/write"] }, ctx)!;
  assert.match(apim.fix, /CCOF admin routing publisher/);
  assert.match(apim.fix, /admin\.gatewayResourceIds/);
  assert.match(apim.commands[0].text, /Invoke-StagedDeployment\.ps1 -Stage 3/);
  assert.match(apim.commands.map((c) => c.text).join("\n"), /starts_with\(roleName, 'CCOF admin routing publisher'\)/);
  assert.doesNotMatch(apim.fix + apim.commands.map((c) => c.label + c.text).join("\n"), /Backend Writer/);
  assert.match(apim.legacy!.commands.map((c) => c.text).join("\n"), /--role "CCOF APIM Backend Writer" --scope "[^"]*apim-cus"/);
});

test("refusals map to their fix: missing APIM write, scope, settings and console role", () => {
  const apim = errorGuide({ status: 502, code: "onboarding_incomplete", problems: [`failedStep:apim:${APIM_B}`, "upstreamStatus:403", "missingAction:Microsoft.ApiManagement/service/backends/write"] }, ctx)!;
  assert.match(apim.fix, /Microsoft\.ApiManagement\/service\/backends\/write/);
  assert.match(allText(apim), new RegExp(`--scope "${APIM_B}"`));
  assert.match(apim.fix, /same values/);

  const scope = errorGuide({ status: 403, code: "resource_out_of_scope" }, ctx)!;
  assert.match(scope.fix, /admin\.discoveryScopes/);
  assert.match(scope.fix, /admin\.resourceIds/);
  assert.match(allText(scope), /Invoke-StagedDeployment\.ps1 -Stage 5/);
  assert.match(scope.fix, /removes? .*hand/i);

  const missing = errorGuide({ status: 503, code: "onboarding_misconfigured", problems: ["setting:ADMIN_GATEWAY_RESOURCE_IDS"] }, ctx)!;
  assert.match(missing.fix, /admin\.gatewayResourceIds/);
  const cosmos = errorGuide({ status: 503, code: "onboarding_misconfigured", problems: ["setting:COSMOS_ENDPOINT"] }, ctx)!;
  assert.match(cosmos.fix, /COSMOS_ENDPOINT/);

  assert.match(errorGuide({ status: 403, code: "write_permission_required" }, ctx)!.fix, /CCOF\.Projects\.Write/);
  assert.match(errorGuide({ status: 503, code: "backend_registry_not_configured" }, ctx)!.fix, /Stage 3/);
  assert.match(errorGuide({ status: 409, code: "backend_id_conflict" }, ctx)!.fix, /another backend ID/i);
  assert.match(errorGuide({ status: 422, code: "preflight_failed" }, ctx)!.fix, /failed row/i);
  assert.match(errorGuide({ status: 422, code: "invalid_onboarding_request", problems: ["backendId:reserved"] }, ctx)!.fix, /onboarding-claim/);
  assert.equal(errorGuide({ status: 500, code: "something_else" }, ctx), null);
});

test("no command grants an Entra or Microsoft Graph permission", () => {
  const all = [
    ...CHECK_IDS.flatMap((id) => [checkGuide({ id, status: "fail", detail: "x" }, ctx), checkGuide({ id, status: "fail", detail: "The console could not read Azure (403 upstream_403). Check the console identity's read roles." }, ctx)]),
    ...["write_permission_required", "resource_out_of_scope", "backend_registry_not_configured", "onboarding_misconfigured", "onboarding_incomplete", "route_not_found"]
      .map((code) => errorGuide({ status: 400, code, problems: ["setting:ADMIN_RESOURCE_IDS", `failedStep:apim:${APIM_A}`, "upstreamStatus:403"] }, ctx)),
    ...prerequisites({ canWrite: true, targets: ctx.targets, discoveryScopes: ctx.discoveryScopes, resourceIds: [] }),
  ];
  const text = all.map((g) => allText(g)).join("\n");
  assert.ok(text.length > 500);
  assert.doesNotMatch(text, /graph\.microsoft\.com|ad app permission|appRoleAssign|admin-consent/i);
});

test("the prerequisites show the console role, the enabled targets and the scope, each with its permission", () => {
  const p = prerequisites({ canWrite: true, targets: ctx.targets, discoveryScopes: ctx.discoveryScopes, resourceIds: [] });
  assert.deepEqual(p.map((x) => x.id), ["console_role", "settings", "admin_roles", "account_ready"]);
  assert.equal(p[0].status, "pass");
  assert.equal(p[1].status, "pass");
  assert.match(p[1].detail, /apim-eus2, apim-cus/);
  assert.equal(p[2].status, "check");
  assert.match(allText(p[2]), new RegExp(`--scope "${APIM_A}"`));
  assert.match(allText(p[2]), new RegExp(`--scope "${APIM_B}"`));
  assert.equal(prerequisites({ canWrite: false, targets: ctx.targets, discoveryScopes: [], resourceIds: [] })[0].status, "fail");
});

test("the stepper follows the form: details, then check, then onboard, then use", () => {
  assert.equal(guideStep({ valid: false, checked: null, done: false }), "details");
  assert.equal(guideStep({ valid: true, checked: null, done: false }), "check");
  assert.equal(guideStep({ valid: true, checked: { ok: false }, done: false }), "check");
  assert.equal(guideStep({ valid: true, checked: { ok: true }, done: false }), "onboard");
  assert.equal(guideStep({ valid: true, checked: { ok: true }, done: true }), "use");
});

// Existing deployments: ADMIN_BACKEND_ONBOARDING unset keeps the feature off, the route 404s, and the
// Backends page shows no onboarding entry point at all, exactly as before the guide.
test("unchanged default: with ADMIN_BACKEND_ONBOARDING unset the route 404s and the page shows nothing", async () => {
  assert.equal(createOnboardingDependencies({}, {} as never, () => null), null);
  assert.equal(createOnboardingDependencies({ ADMIN_BACKEND_ONBOARDING: "True" }, {} as never, () => null), null);
  assert.equal(entryPoint({ status: 404, code: "route_not_found" }, null, true), "hidden");
  assert.equal(entryPoint({ status: 404, code: "route_not_found" }, null, false), "hidden");
  assert.equal(entryPoint(null, { enabled: true, editable: true }, true), "button");
  assert.equal(entryPoint(null, { enabled: true, editable: false }, true), "hidden");
  assert.equal(entryPoint(null, { enabled: true, editable: true }, false), "hidden");
  assert.equal(entryPoint({ status: 503, code: "onboarding_misconfigured" }, null, true), "setup");
  assert.equal(entryPoint({ status: 503, code: "onboarding_misconfigured" }, null, false), "hidden");
  assert.equal(entryPoint({ status: 500, code: "internal_error" }, null, true), "notice");
  assert.equal(entryPoint(null, null, true), "hidden");
});
