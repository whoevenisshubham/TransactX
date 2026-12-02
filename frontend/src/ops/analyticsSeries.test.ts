import { test } from "node:test";
import assert from "node:assert/strict";
import { analyticsSeries, buildLatencySegments } from "./AnalyticsCharts";
import type { AnalyticsWindow } from "./contracts";

const window: AnalyticsWindow = {
  id: "one",
  entityType: "bank",
  entityId: "BANK-A",
  from: "2026-10-11T00:00:00Z",
  to: "2026-10-11T00:05:00Z",
  sampleCount: 2,
  featureSchemaVersion: "v1",
  features: {
    timeoutRate: null,
    failureRate: 0,
    p95LatencyMs: null,
    oldestRecoveryAgeMs: null,
    recoveryAttemptsPerPayment: null,
    healthAvailabilityRate: null,
  },
  baselineAlert: null,
  model: { version: null, status: "unavailable", score: null, threshold: null },
  advisory: true,
};

test("analytics never combines banks, execution targets, durations or schemas", () => {
  const groups = analyticsSeries([
    window,
    { ...window, id: "two", entityId: "BANK-B" },
    { ...window, id: "three", entityType: "execution_target" },
    { ...window, id: "four", to: "2026-10-11T00:10:00Z" },
    { ...window, id: "five", featureSchemaVersion: "v2" },
  ]);
  assert.equal(groups.length, 5);
  assert.deepEqual(
    groups.map((group) => group.items.length),
    [1, 1, 1, 1, 1],
  );
});

test("time ordering preserves genuine gaps, null measurements and input order", () => {
  const later = {
    ...window,
    id: "later",
    from: "2026-10-11T01:00:00Z",
    to: "2026-10-11T01:05:00Z",
  };
  const input = [later, window];
  const groups = analyticsSeries(input);
  assert.deepEqual(
    groups[0].items.map((item) => item.id),
    ["one", "later"],
  );
  assert.deepEqual(
    input.map((item) => item.id),
    ["later", "one"],
  );
  assert.equal(groups[0].items[1].from, later.from);
  assert.equal(groups[0].items[0].features.timeoutRate, null);
  assert.equal(groups[0].items[0].features.failureRate, 0);
});

test("invalid intervals cannot become a plotted zero window", () => {
  assert.equal(
    analyticsSeries([
      { ...window, to: window.from },
      { ...window, from: "invalid" },
    ]).length,
    0,
  );
});

test("latency segments break at unavailable null windows and unobserved time gaps", () => {
  const makeWin = (id: string, from: string, to: string, p95: number | null): AnalyticsWindow => ({
    ...window,
    id,
    from,
    to,
    features: { ...window.features, p95LatencyMs: p95 },
  });

  const items = [
    makeWin("w1", "2026-10-11T00:00:00Z", "2026-10-11T00:05:00Z", 100),
    makeWin("w2", "2026-10-11T00:05:00Z", "2026-10-11T00:10:00Z", 150),
    // Null unavailable window breaks line between w2 and w4
    makeWin("w3", "2026-10-11T00:10:00Z", "2026-10-11T00:15:00Z", null),
    makeWin("w4", "2026-10-11T00:15:00Z", "2026-10-11T00:20:00Z", 300),
    // Unobserved gap between 00:20 and 00:30 breaks line between w4 and w5
    makeWin("w5", "2026-10-11T00:30:00Z", "2026-10-11T00:35:00Z", 220),
    makeWin("w6", "2026-10-11T00:35:00Z", "2026-10-11T00:40:00Z", 250),
  ];

  const startMs = Date.parse(items[0].from);
  const endMs = Date.parse(items[items.length - 1].to);
  const scaleX = (t: number) => 48 + ((t - startMs) / (endMs - startMs)) * 516;
  const segments = buildLatencySegments(items, scaleX, 300);

  assert.equal(segments.length, 3);
  assert.equal(segments[0].length, 2, "w1 and w2 stay connected");
  assert.equal(segments[1].length, 1, "w4 stands alone across null + gap");
  assert.equal(segments[2].length, 2, "w5 and w6 stay connected");
});
