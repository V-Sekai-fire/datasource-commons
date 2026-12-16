// Gates for the page's read-only probe, globalThis.cubeSandbox, which tests and the lab's per-island
// counts read: islandAuthority() from the island heartbeats and freezeMeter() from the feed's corrections.
// Run: node net/probe-gate.mjs

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { suite } from "./check.mjs";
import { AuthorityGaps } from "./authority-gaps.mjs";

const { test, run } = suite("probe gate");

const ZONE = 7777;
const probeOf = async (parts) => (await import("./probe.mjs")).cubeSandboxProbe(parts);
async function partsAt(nowMs) {
	const { FreezeMeter } = await import("./blend.mjs");
	return { authorityGaps: new AuthorityGaps(), meter: new FreezeMeter(), now: () => nowMs };
}

test("the probe has only islandAuthority and freezeMeter, and nothing can be added to it or replaced", async () => {
	const probe = await probeOf(await partsAt(0));
	assert.deepEqual(Object.keys(probe).sort(), ["freezeMeter", "islandAuthority"]);
	assert.ok(Object.isFrozen(probe));
	assert.throws(() => { probe.islandAuthority = () => ({}); });
	assert.throws(() => { probe.reset = () => true; });
});

test("islandAuthority() is each island's heartbeat report at the probe's clock, and survives JSON", async () => {
	const parts = await partsAt(500);
	parts.authorityGaps.receive({ zone: ZONE, owner: (1n << 64n) - 1n, epoch: (1n << 63n) + 1n, tick: 0n, durableTick: 0n }, 0);
	const report = (await probeOf(parts)).islandAuthority();
	assert.deepEqual(JSON.parse(JSON.stringify(report)), report);
	const island = report[ZONE];
	assert.deepEqual([island.owner, island.epoch, island.inGap, island.silenceMs], ["18446744073709551615", "9223372036854775809", true, 500]);
});

test("freezeMeter() is each island's corrections, and changing what it returns changes nothing", async () => {
	const parts = await partsAt(0);
	parts.meter.classify(ZONE, [12345, 0, 0], [30000, 0, 0], { deltaTicks: 6, restarted: false });
	const probe = await probeOf(parts);
	const first = probe.freezeMeter();
	assert.deepEqual([first[ZONE].corrections, first[ZONE].snaps, first[ZONE].largestErrorUm], [1, 0, 12345]);
	first[ZONE].corrections = 99;
	assert.equal(probe.freezeMeter()[ZONE].corrections, 1);
});

test("the page installs the probe on globalThis.cubeSandbox from its heartbeat report and its meter", () => {
	const page = readFileSync(new URL("../index.html", import.meta.url), "utf8");
	assert.match(page, /import \{ cubeSandboxProbe \} from "\.\/net\/probe\.mjs";/);
	assert.match(page, /globalThis\.cubeSandbox = cubeSandboxProbe\(\{ authorityGaps, meter: feedView\.meter, now: \(\) => performance\.now\(\) \}\);/);
});

await run();
