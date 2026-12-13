import { test } from "node:test";
import assert from "node:assert/strict";
import type { Container } from "@azure/cosmos";
import { createRegistryStore } from "../src/backend-routing.ts";

// Release review 2026-12-13: the publication fence (Cosmos lease documents, 409 registry_publication_in_progress)
// must not apply to registry saves unless ADMIN_ROUTING_PUBLISH_ENABLED is on; existing deployments keep main's save.
function fakeContainer() {
  const created: Record<string, unknown>[] = [];
  const container = {
    items: { create: async (doc: Record<string, unknown>) => { created.push(doc); return { etag: `"e${created.length}"` }; } },
    item: () => ({ read: async () => ({ resource: undefined }), replace: async () => ({ etag: '"r"' }), delete: async () => ({}) }),
  } as unknown as Container;
  return { container, created };
}
const entry = { backendId: "b1" } as never;

test("registry saves are unfenced when routing publication is off (unchanged default)", async () => {
  const { container, created } = fakeContainer();
  const store = createRegistryStore(container, { fenced: false });
  assert.equal(store.withVersions, undefined);
  assert.equal(await store.save(entry, null), '"e1"');
  assert.deepEqual(created.map((d) => d.kind), ["backendRegistration"]);
});

test("registry saves are fenced when routing publication is on", () => {
  const { container } = fakeContainer();
  assert.equal(typeof createRegistryStore(container, { fenced: true }).withVersions, "function");
});
