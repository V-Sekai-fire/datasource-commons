// Regression tests for the client hazards of issue #116 fixed so far (Step 4). Each test is the shortest
// concrete sequence of datagrams or replies that broke the client. Every test runs, so one red test
// does not hide the others; the process exits non-zero if any failed.
// Run: node net/hazards.mjs

import assert from "node:assert/strict";
import { Class } from "./entity-packet.mjs";
import { SandboxState } from "./reconcile.mjs";
import { SampleClock } from "./sample-clock.mjs";

const failures = [];
function test(name, body) {
	try { body(); console.log("  ok:", name); }
	catch (e) { failures.push(name); console.log("  FAIL:", name, "\n       ", String(e.message).split("\n")[0]); }
}

const packet = (zone, gid, owner, hlc, posX = 0n) => ({
	gid, posUm: [posX, 0n, 0n], vel: [0, 0, 0], accel: [0, 0, 0], hlc: BigInt(hlc),
	classOwner: (Class.prop << 24) | (owner & 0xffffff), subIndex: zone, rot: [0, 0, 0], angVel: [0, 0, 0],
	payload: new Uint8Array(0),
});

// Hazard 1: a reordered datagram older than the newest accepted one must not overwrite it.
test("stale datagram: older hlc after newer is dropped", () => {
	const feed = new SandboxState();
	feed.ingest(packet(7777, 1, 101, 10, 100n));
	feed.ingest(packet(7777, 1, 202, 5, 50n)); // sent earlier, arrived later
	const track = feed.get(7777, 1);
	assert.equal(track.hlc, 10n);
	assert.equal(track.ownerId, 101);
	assert.equal(track.posUm[0], 100n);
});

// The ordering must not wedge a cube if the authority's clock restarts (a world reset). A restarted
// authority keeps sending, a frame a tick, for longer than any run of reordered frames lasts.
test("clock restart: a run of older hlc is accepted as a new epoch, not frozen out", () => {
	const feed = new SandboxState();
	const tickMs = 1000 / 64;
	feed.ingest(packet(7777, 1, 101, 1000000, 100n), 0);
	for (let hlc = 0; hlc < 20; hlc++) feed.ingest(packet(7777, 1, 101, hlc, BigInt(hlc)), (hlc + 1) * tickMs);
	assert.equal(feed.get(7777, 1).hlc, 19n);
});

// Hazard 4 (the issue's numbering; 2 and 3 are still open): the same gid on two islands must keep separate sample times.
test("sample clock keeps two islands' gid-1 cubes apart", () => {
	const sampleClock = new SampleClock();
	sampleClock.record(7777, 1, 0);
	sampleClock.record(7778, 1, 1000);
	assert.equal(sampleClock.lagTicks(7777, 1, 1000, 100, 20), 10);
	assert.equal(sampleClock.lagTicks(7778, 1, 1000, 100, 20), 0);
});

if (failures.length) { console.log(`\n${failures.length} FAILED:\n  - ${failures.join("\n  - ")}`); process.exit(1); }
console.log("\nALL HAZARD TESTS PASSED");
