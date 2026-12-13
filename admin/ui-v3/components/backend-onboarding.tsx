import { useEffect, useRef, useState } from "react";
import { ApiFailure, api } from "../lib/api.ts";
import { allowedAccounts, onboardingBody, onboardingProblems, suggestBackendId } from "../lib/onboarding.ts";
import type { OnboardingDraft, OnboardingScope } from "../lib/onboarding.ts";
import { checkGuide, checkTitle, errorGuide, guideStep, prerequisites } from "../lib/onboarding-guide.ts";
import type { GuideCommand, GuideContext, GuideFix, GuideStep } from "../lib/onboarding-guide.ts";
import { href } from "../lib/router.ts";
import { useSession } from "./shell.tsx";
import { Button, ErrorNote, Field, Icon, Section, StatePill } from "./ui.tsx";

// ADR 0040. Onboard a Foundry account that already exists, with its private endpoint and APIM roles in
// place: Check runs the read-only preflight, Onboard writes the APIM backend (every region), the
// gateway descriptor and the registry entry. Rerunning with the same values finishes a partial run.
// The guide (lib/onboarding-guide.ts) shows who must fix each failed row and the exact commands.

interface Check { id: string; status: "pass" | "warn" | "fail"; detail: string }
interface Preflight { ok: boolean; checks: Check[]; endpoint: string | null }
interface Step { step: string; result: "created" | "exists" }

const EMPTY: OnboardingDraft = { foundryResourceId: "", backendId: "", displayName: "", deployments: "", inferenceGeo: "global" };
const stepName = (s: string) => s.startsWith("apim:") ? `APIM backend in ${s.split("/").pop()}` : s === "descriptor" ? "Gateway descriptor" : "Registry entry";
const PILL = { pass: "available", warn: "warning", fail: "failed", check: "unknown" } as const;
const PILL_LABEL = { pass: "ready", warn: "warning", fail: "fix needed", check: "checked by Check" } as const;
const STEPS: { id: GuideStep | "prepare"; label: string }[] = [
  { id: "prepare", label: "Before you start" }, { id: "details", label: "Account details" }, { id: "check", label: "Check" },
  { id: "onboard", label: "Onboard" }, { id: "use", label: "Use it" },
];

export function CopyCommand({ command }: { command: GuideCommand }) {
  const [state, setState] = useState<"idle" | "copied" | "manual">("idle");
  const code = useRef<HTMLElement>(null);
  const copy = async () => {
    try { await navigator.clipboard.writeText(command.text); setState("copied"); } catch {
      // Clipboard can be blocked (non-secure context, policy): select the text so Ctrl+C works.
      const range = document.createRange();
      if (code.current) { range.selectNodeContents(code.current); getSelection()?.removeAllRanges(); getSelection()?.addRange(range); }
      setState("manual");
    }
  };
  return (
    <div className="onb-cmd">
      <p className="hint">{command.label}</p>
      <div className="onb-cmd-row">
        <pre className="code-block onb-code"><code ref={code}>{command.text}</code></pre>
        <Button size="small" onClick={copy} aria-label={`Copy command: ${command.label}`}>{state === "copied" ? "Copied" : "Copy"}</Button>
      </div>
      <span className="visually-hidden" role="status" aria-live="polite">{state === "copied" ? "Command copied" : state === "manual" ? "Copy is blocked. The command is selected: press Ctrl+C." : ""}</span>
    </div>
  );
}

export function GuideFixView({ fix, open, label = "How to fix" }: { fix: GuideFix; open?: boolean; label?: string }) {
  return (
    <details className="onb-fix" open={open}>
      <summary>{label}{fix.commands.length ? ` (${fix.commands.length} command${fix.commands.length > 1 ? "s" : ""})` : ""}</summary>
      <div className="onb-fix-body">
        <p><strong>Who:</strong> {fix.who}</p>
        <p>{fix.fix}</p>
        {fix.commands.map((c, i) => <CopyCommand key={i} command={c} />)}
        {fix.legacy && (
          <details className="onb-legacy">
            <summary>Legacy alternative</summary>
            <p>{fix.legacy.note}</p>
            {fix.legacy.commands.map((c, i) => <CopyCommand key={i} command={c} />)}
          </details>
        )}
      </div>
    </details>
  );
}

function Stepper({ current }: { current: GuideStep }) {
  const at = STEPS.findIndex((s) => s.id === current);
  return (
    <ol className="onb-steps" aria-label="Onboarding progress">
      {STEPS.map((s, i) => (
        <li key={s.id} className={i === at ? "is-current" : i < at ? "is-done" : undefined} aria-current={i === at ? "step" : undefined}>
          <span className="step-num" aria-hidden="true">{i < at ? <Icon name="check" size={14} /> : i + 1}</span>
          <span>{s.label}{i < at ? <span className="visually-hidden"> (done)</span> : null}</span>
        </li>
      ))}
    </ol>
  );
}

export function BackendOnboarding({ scope, onDone, onCancel }: { scope: OnboardingScope & { targets: string[] }; onDone: () => void; onCancel: () => void }) {
  const session = useSession();
  const [d, setD] = useState<OnboardingDraft>(EMPTY);
  const [idTouched, setIdTouched] = useState(false);
  const [checked, setChecked] = useState<Preflight | null>(null);
  const [steps, setSteps] = useState<{ steps: Step[]; changed: boolean; differences?: string[] } | null>(null);
  const [busy, setBusy] = useState<"check" | "onboard" | null>(null);
  const [error, setError] = useState<unknown>(null);
  const results = useRef<HTMLHeadingElement>(null);
  const [focusResults, setFocusResults] = useState(0);
  useEffect(() => { if (focusResults) results.current?.focus(); }, [focusResults]);

  const problems = onboardingProblems(d, scope);
  const valid = !Object.keys(problems).length;
  const set = (patch: Partial<OnboardingDraft>) => { setD({ ...d, ...patch }); setChecked(null); setSteps(null); setError(null); };
  const setAccount = (v: string) => set({ foundryResourceId: v.trim(), ...(idTouched ? {} : { backendId: suggestBackendId(v) }) });
  const done = Boolean(steps && !error);
  const current = guideStep({ valid, checked, done });
  const ctx: GuideContext = { accountId: d.foundryResourceId, targets: scope.targets, discoveryScopes: scope.discoveryScopes, resourceIds: scope.resourceIds };
  const prereqs = prerequisites({ canWrite: session.canWrite, ...ctx });
  const failure = error instanceof ApiFailure ? errorGuide({ status: error.status, code: error.code, problems: error.problems }, ctx) : null;

  const run = async (kind: "check" | "onboard") => {
    setBusy(kind); setError(null);
    try {
      const r = await api(kind === "check" ? "/api/v3/backend-onboarding/preflight" : "/api/v3/backend-onboarding", { method: "POST", body: onboardingBody(d) });
      if (kind === "check") setChecked(r.data);
      else { setSteps({ steps: r.data.steps, changed: r.data.changed, differences: r.data.differences }); onDone(); }
    } catch (e) {
      const body = e instanceof ApiFailure ? e.body : null;
      if (body?.preflight) setChecked(body.preflight as Preflight);
      if (Array.isArray(body?.steps)) setSteps({ steps: body.steps as Step[], changed: true });
      setError(e);
    } finally { setBusy(null); setFocusResults((n) => n + 1); }
  };

  const regions = scope.targets.map((t) => t.split("/").pop()).join(" and ");
  const allowed = allowedAccounts(scope);
  const failing = checked?.checks.filter((c) => c.status !== "pass").length ?? 0;
  return (
    <Section title="Onboard a Foundry account" description={<>Adds an existing Foundry account to {regions || "the gateway"}, the gateway descriptor and the backend registry. No project uses it until an editor selects it. Full guide: docs/runbooks/FOUNDRY-ONBOARDING.md.</>}>
      <Stepper current={current} />

      <details className="onb-panel" open={!checked && !steps}>
        <summary>Before you start <span className="muted">· who needs which permission</span></summary>
        <ul className="onb-list">
          {prereqs.map((p) => (
            <li key={p.id} className="onb-item">
              <div className="onb-item-head">
                <StatePill state={PILL[p.status]} label={PILL_LABEL[p.status]} />
                <strong>{p.title}</strong>
              </div>
              <p className="onb-detail">{p.detail}</p>
              {p.status !== "pass" || p.id === "settings" ? <GuideFixView fix={p} open={p.status === "fail"} label={p.status === "pass" ? "How to change" : "How to fix"} /> : null}
            </li>
          ))}
        </ul>
      </details>

      <fieldset className="onb-panel onb-form" disabled={busy !== null}>
        <legend>Account details</legend>
        <div className="form-grid">
          <Field label="Foundry account resource ID" error={d.foundryResourceId ? problems.foundryResourceId : null}
            hint={<>Azure portal: the account's Overview → JSON View → Resource ID.{" "}
              {allowed.accounts.length || allowed.scopes.length ? <>Allowed:{" "}
                {allowed.accounts.map((a) => <button key={a.id} type="button" className="chip" title={a.id} onClick={() => setAccount(a.id)}>{a.name}</button>)}
                {allowed.scopes.length ? <> any account in {allowed.scopes.join(", ")}</> : null}</> : "No accounts are allowed (ADMIN_RESOURCE_IDS or ADMIN_DISCOVERY_SCOPES)."}</>}>
            {(id, h) => <input id={id} aria-describedby={h} aria-invalid={Boolean(d.foundryResourceId && problems.foundryResourceId) || undefined} className="input mono" value={d.foundryResourceId} spellCheck={false} autoComplete="off"
              placeholder="/subscriptions/…/providers/Microsoft.CognitiveServices/accounts/…" onChange={(e) => setAccount(e.target.value)} />}</Field>
          <Field label="Backend ID" error={d.backendId ? problems.backendId : null} hint="Filled from the account name. Projects and APIM refer to the backend by this ID; it can't be changed later.">
            {(id, h) => <input id={id} aria-describedby={h} aria-invalid={Boolean(d.backendId && problems.backendId) || undefined} className="input mono" value={d.backendId} spellCheck={false} autoComplete="off"
              onChange={(e) => { setIdTouched(true); set({ backendId: e.target.value.trim() }); }} />}</Field>
          <Field label="Display name" hint="Optional; defaults to the account name." error={problems.displayName ?? null}>
            {(id, h) => <input id={id} aria-describedby={h} className="input" maxLength={120} value={d.displayName} onChange={(e) => set({ displayName: e.target.value })} />}</Field>
          <Field label="Deployments" hint="Optional, comma-separated; blank means every succeeded deployment on the account.">
            {(id, h) => <input id={id} aria-describedby={h} className="input mono" value={d.deployments} spellCheck={false} onChange={(e) => set({ deployments: e.target.value })} />}</Field>
          <Field label="Inference geography" hint="Fallbacks must match their primary.">{(id, h) => <select id={id} aria-describedby={h} className="input" value={d.inferenceGeo} onChange={(e) => set({ inferenceGeo: e.target.value })}>
            {["global", "us", "eu"].map((g) => <option key={g} value={g}>{g}</option>)}</select>}</Field>
        </div>
      </fieldset>

      <div className="onb-panel" aria-busy={busy !== null || undefined}>
        <h3 className="onb-panel-title" tabIndex={-1} ref={results}>Check and onboard</h3>
        {!checked && !steps && !error && <p className="muted onb-detail">{valid ? "Run Check. It only reads Azure and changes nothing." : "Enter the account resource ID to enable Check."}</p>}
        {checked && !done && (
          <>
            <p className={`notice ${checked.ok ? "notice-info" : "notice-warn"}`} role="status">
              <Icon name={checked.ok ? "check" : "warn"} />
              <span>{checked.ok ? `All checks passed${failing ? ` (${failing} warning${failing > 1 ? "s" : ""})` : ""}. Onboard is ready.` : `${checked.checks.filter((c) => c.status === "fail").length} check(s) need a fix. Open "How to fix", run the commands in Azure, then Check again.`}</span>
            </p>
            <ul className="onb-list" aria-label="Preflight checks">
              {checked.checks.map((c) => {
                const fix = checkGuide(c, ctx);
                return (
                  <li key={c.id} className={`onb-item onb-${c.status}`}>
                    <div className="onb-item-head">
                      <StatePill state={PILL[c.status]} label={c.status} />
                      <strong>{checkTitle(c.id)}</strong>
                    </div>
                    <p className="onb-detail">{c.detail}</p>
                    {fix && <GuideFixView fix={fix} open={c.status === "fail"} />}
                  </li>
                );
              })}
            </ul>
          </>
        )}
        {done && <p className="notice notice-info" role="status"><Icon name="check" /><span>{steps?.changed ? <>Onboarded <code>{d.backendId}</code>. Next: choose it for a project (see Use it, below).</> : "Already onboarded: nothing changed."}</span></p>}
        {steps && (
          <ul className="onb-list" aria-label={steps.changed ? "Onboarding steps" : "Already onboarded: nothing changed"}>
            {steps.steps.map((s) => (
              <li key={s.step} className="onb-item onb-item-row">
                <StatePill state={s.result === "created" ? "created" : "current"} label={s.result} /> <span>{stepName(s.step)}</span>
              </li>
            ))}
          </ul>
        )}
        {steps?.differences?.length ? <div className="notice notice-warn" role="status"><Icon name="warn" /><div>The registry entry was kept as it is. It differs from these values: {steps.differences.join(", ")}. Change it in the Registered backends list if needed.</div></div> : null}
        {Boolean(error) && <ErrorNote error={error} />}
        {failure && <GuideFixView fix={failure} open />}
        <div className="form-actions">
          <Button variant={checked?.ok ? "default" : "primary"} disabled={!valid || busy !== null} busy={busy === "check"} onClick={() => run("check")}>Check</Button>
          <Button variant="primary" disabled={!valid || !checked?.ok || done || busy !== null} busy={busy === "onboard"} onClick={() => run("onboard")}>Onboard</Button>
          <Button variant="quiet" disabled={busy !== null} onClick={onCancel}>{done ? "Close" : "Cancel"}</Button>
          {valid && !checked?.ok && !done && <span className="hint">Onboard is enabled after Check passes.</span>}
        </div>
      </div>

      <details className="onb-panel" open={done}>
        <summary>Use it <span className="muted">· after Onboard</span></summary>
        <ol className="plain-list onb-next">
          <li>Open the project, then <strong>Settings → Foundry backend</strong>, and choose <code>{d.backendId || "the backend ID"}</code>. Needs CCOF.Projects.Write. <a href={href("/projects")}>Projects</a></li>
          <li>Optional: under <strong>Settings → Backend failover</strong>, add it as a fallback. Fallbacks must use the same geography, and the primary needs an enabled circuit breaker.</li>
          <li>On the project, <strong>Routing and Apply now</strong>: Publish routing needs the CCOF admin routing publisher role on every APIM (<code>routing_permission_required</code> if missing); Apply now needs <code>admin.applyNow</code>.</li>
          <li>Verify: the backend appears in Registered backends, and the change is in the <a href={href("/audit?operation=v3/backend-onboarding")}>audit log</a>. Then send a test request through the project's gateway key.</li>
        </ol>
      </details>
    </Section>
  );
}
