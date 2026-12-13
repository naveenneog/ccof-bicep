import assert from "node:assert/strict";
import test from "node:test";
import { mkdtemp, rm } from "node:fs/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import { join } from "node:path";
import { build } from "esbuild";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";

test("operation controls disable only the denied feature and explain its exact grant", async () => {
  const directory = await mkdtemp(fileURLToPath(new URL("./.self-service-ui-", import.meta.url)));
  try {
    const output = join(directory, "view.mjs");
    await build({
      entryPoints: [fileURLToPath(new URL("../ui-v3/components/self-service.tsx", import.meta.url))],
      outfile: output, bundle: true, packages: "external", platform: "node", format: "esm", jsx: "automatic", logLevel: "silent",
    });
    const { OperationActions, OperationProgress } = await import(pathToFileURL(output).href);
    const capabilities = {
      "publish-routing": { state: "permission_required", reason: "missing_action", requirements: [{ action: "Microsoft.ApiManagement/service/backends/write", scope: "/approved/apim-A" }] },
      apply: { state: "available", requirements: [] },
    };
    const html = renderToStaticMarkup(React.createElement(OperationActions, { capabilities, readOnly: false, busy: false, onSelect: () => {} }));
    assert.match(html, /disabled=""[^>]*>Publish routing|disabled=""[^>]*>.*?Publish routing/s);
    assert.match(html, /backends\/write/);
    assert.match(html, /\/approved\/apim-A/);
    assert.match(html, /<button(?![^>]*disabled)[^>]*>Apply now<\/button>/);
    const reader = renderToStaticMarkup(React.createElement(OperationActions, { capabilities, readOnly: true, busy: false, onSelect: () => {} }));
    assert.doesNotMatch(reader, /<button(?![^>]*disabled)[^>]*>Apply now<\/button>/);
    const progress = renderToStaticMarkup(React.createElement(OperationProgress, { job: { state: "running", phase: "sync_requested" } }));
    assert.match(progress, /not completed/i);
    assert.doesNotMatch(progress, /Configuration is applied/);
  } finally { await rm(directory, { recursive: true, force: true }); }
});

test("history hides the Source version column only when the server records no source version", async () => {
  const directory = await mkdtemp(fileURLToPath(new URL("./.self-service-ui-", import.meta.url)));
  try {
    const output = join(directory, "history.mjs");
    await build({
      entryPoints: [fileURLToPath(new URL("../ui-v3/components/self-service-history.tsx", import.meta.url))],
      outfile: output, bundle: true, packages: "external", platform: "node", format: "esm", jsx: "automatic", logLevel: "silent",
    });
    const { HistoryVersions } = await import(pathToFileURL(output).href);
    const render = (sourceEtag: string | null) => renderToStaticMarkup(React.createElement(HistoryVersions, {
      versions: [{ versionId: "config:abc", createdAt: "2026-12-01T00:00:00.000Z", sourceEtag }], readOnly: false, busy: false, onPreview: () => {},
    }));
    assert.doesNotMatch(render(null), /Source version/);
    assert.match(render(null), /config:abc/);
    // Unchanged when a server does return a source version.
    assert.match(render('"etag-1"'), /Source version[\s\S]*&quot;etag-1&quot;/);
  } finally { await rm(directory, { recursive: true, force: true }); }
});

test("a 412 in the review offers Reload only where the page supplies it", async () => {
  const directory = await mkdtemp(fileURLToPath(new URL("./.self-service-ui-", import.meta.url)));
  try {
    const output = join(directory, "review.mjs");
    const ui = fileURLToPath(new URL("../ui-v3/components/ui.tsx", import.meta.url)).replaceAll("\\", "/");
    const api = fileURLToPath(new URL("../ui-v3/lib/api.ts", import.meta.url)).replaceAll("\\", "/");
    await build({
      stdin: { contents: `export { Review } from "${ui}"; export { ApiFailure } from "${api}";`, resolveDir: directory, loader: "ts" },
      outfile: output, bundle: true, packages: "external", platform: "node", format: "esm", jsx: "automatic", logLevel: "silent",
    });
    const { Review, ApiFailure } = await import(pathToFileURL(output).href);
    const changes = [{ path: "displayName", before: "A", after: "B" }];
    const render = (error: unknown, onReload?: () => void) => renderToStaticMarkup(React.createElement(Review, { changes, error, onConfirm: () => {}, onCancel: () => {}, onReload }));
    const conflict = new ApiFailure(412, { error: "etag_mismatch" });
    assert.match(render(conflict, () => {}), />Reload latest version</);
    assert.doesNotMatch(render(conflict), /Reload latest version/);
    assert.doesNotMatch(render(new ApiFailure(400, { error: "validation_failed" }), () => {}), /Reload latest version/);
    assert.doesNotMatch(render(null, () => {}), /Reload latest version/);
  } finally { await rm(directory, { recursive: true, force: true }); }
});

test("the active tab scrolls horizontally into a narrow tab strip and visible tabs never move it", async () => {
  const directory = await mkdtemp(fileURLToPath(new URL("./.self-service-ui-", import.meta.url)));
  try {
    const output = join(directory, "tabs.mjs");
    await build({
      entryPoints: [fileURLToPath(new URL("../ui-v3/components/ui.tsx", import.meta.url))],
      outfile: output, bundle: true, packages: "external", platform: "node", format: "esm", jsx: "automatic", logLevel: "silent",
    });
    const { revealTab } = await import(pathToFileURL(output).href);
    const strip = (scrollLeft: number) => ({ scrollLeft, getBoundingClientRect: () => ({ left: 0, right: 390 }) });
    const tab = (left: number, right: number) => ({ getBoundingClientRect: () => ({ left, right }) });
    const right = strip(0); revealTab(right, tab(500, 600)); assert.equal(right.scrollLeft, 210);
    const left = strip(300); revealTab(left, tab(-50, 40)); assert.equal(left.scrollLeft, 250);
    const visible = strip(17); revealTab(visible, tab(10, 120)); assert.equal(visible.scrollLeft, 17);
    revealTab(null, null);
  } finally { await rm(directory, { recursive: true, force: true }); }
});
