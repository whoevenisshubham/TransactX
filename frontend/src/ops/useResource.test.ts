import assert from "node:assert/strict";
import test from "node:test";
import {
  applyResourceFailure,
  applyResourceSuccess,
  createInitialResourceState,
  resetResourceState,
  type ResourceLoader,
} from "./useResource";

test("useResource state guards reject writes from a superseded loader", () => {
  const initialLoad: ResourceLoader<string> = async () => "stale";
  const replacementLoad: ResourceLoader<string> = async () => "fresh";

  const seeded = applyResourceSuccess(
    createInitialResourceState("worklist", initialLoad, 0),
    { key: "worklist", revision: 0, load: initialLoad },
    "initial-data",
    "2026-12-02T05:00:00.000Z",
  );
  assert.equal(seeded.resource.data, "initial-data");
  assert.equal(seeded.resource.stale, false);

  // Token change replaces `load` while `key` and `revision` remain unchanged.
  const resetForReplacement = resetResourceState(seeded, "worklist", 0, replacementLoad);
  assert.equal(resetForReplacement.resource.data, "initial-data");
  assert.equal(resetForReplacement.resource.refreshing, true);
  assert.equal(resetForReplacement.resource.stale, true);

  const afterSupersededSuccess = applyResourceSuccess(
    resetForReplacement,
    { key: "worklist", revision: 0, load: initialLoad },
    "superseded-data",
    "2026-12-02T05:01:00.000Z",
  );
  assert.equal(afterSupersededSuccess, resetForReplacement);

  const afterSupersededFailure = applyResourceFailure(
    resetForReplacement,
    { key: "worklist", revision: 0, load: initialLoad },
    new Error("superseded failure"),
  );
  assert.equal(afterSupersededFailure, resetForReplacement);

  const afterCurrentSuccess = applyResourceSuccess(
    resetForReplacement,
    { key: "worklist", revision: 0, load: replacementLoad },
    "replacement-data",
    "2026-12-02T05:02:00.000Z",
  );
  assert.equal(afterCurrentSuccess.resource.data, "replacement-data");
  assert.equal(afterCurrentSuccess.resource.refreshing, false);
  assert.equal(afterCurrentSuccess.resource.stale, false);
});

test("useResource state guards reject key and revision mismatches and preserve error fallback", () => {
  const loadA: ResourceLoader<string> = async () => "a";
  const stateA = resetResourceState(
    createInitialResourceState("key-b", loadA, 1),
    "key-b",
    1,
    loadA,
  );

  assert.equal(
    applyResourceSuccess(stateA, { key: "key-a", revision: 1, load: loadA }, "wrong-key"),
    stateA,
  );
  assert.equal(
    applyResourceSuccess(stateA, { key: "key-b", revision: 0, load: loadA }, "wrong-rev"),
    stateA,
  );

  const failed = applyResourceFailure(
    stateA,
    { key: "key-b", revision: 1, load: loadA },
    "non-error-throw",
  );
  assert.equal(failed.resource.loading, false);
  assert.equal(failed.resource.refreshing, false);
  assert.equal(failed.resource.error, "Could not load this resource.");
});
