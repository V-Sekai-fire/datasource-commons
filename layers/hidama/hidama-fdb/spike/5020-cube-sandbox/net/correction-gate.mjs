// Gates for how the page draws a cube from the feed when a sample corrects it (net/feed-view.mjs and
// net/blend.mjs). A correction is measured at the instant its sample arrives, and fades out over
// CORRECTION_BLEND_MS. One over the predictive BVH ghost bound, ghostBound(|v|, A_half, δ_fail) on any
// axis, counts as a snap; a clock restart (a RESET) jumps at once.
// Run: node net/correction-gate.mjs

import assert from "node:assert/strict";
import { suite } from "./check.mjs";
import { Class, V_MAX_UM_PER_TICK } from "./entity-packet.mjs";
import { CUBE_A_HALF_UM_PER_TICK2, DEFAULT_DELTA_FAIL_TICKS, ghostBound } from "./ghost-bound.mjs";
import { RAW_MAX } from "./predict.mjs";

const { test, run } = suite("correction gate");

const ZONE = 7777, OTHER_ZONE = 7778, GID = 4;
const TICK_MS = 1000 / 64;
const DELTA_TICKS = DEFAULT_DELTA_FAIL_TICKS;
const SPEED_CODE = 2048; // about 1.95 m/s along x
const SPEED_UM_PER_TICK = (SPEED_CODE * V_MAX_UM_PER_TICK) / Number(RAW_MAX);
const TWIST_45_DEGREES = 8192;
const IDENTITY = { x: 0, y: 0, z: 0, w: 1 };
const boundAt = (speedUmPerTick) => Number(ghostBound(Math.round(speedUmPerTick), CUBE_A_HALF_UM_PER_TICK2, DELTA_TICKS));
const degreesBetween = (a, b) => (2 * Math.acos(Math.min(1, Math.abs(a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w))) * 180) / Math.PI;

const frame = ({ x = 0, velocityCode = SPEED_CODE, hlc = 5n, twist = 0, zone = ZONE, owner = 0 }) => ({
	gid: GID, subIndex: zone, classOwner: (Class.prop << 24) | owner, hlc, posUm: [BigInt(Math.round(x)), 250000n, 0n],
	vel: [velocityCode, 0, 0], accel: [0, 0, 0], rot: [0, 0, twist], angVel: [0, 0, 0], payload: new Uint8Array(0),
});

async function viewOf() {
	const { FeedView } = await import("./feed-view.mjs");
	return new FeedView({ tickMs: TICK_MS, deltaFailTicks: DELTA_TICKS });
}
const drawnX = (view, nowMs, zone = ZONE) => view.draw(zone, GID, nowMs).posUm[0];
const predictedX = (view, nowMs, zone = ZONE) => view.predicted(zone, GID, nowMs).posUm[0];

test("?delta_fail_ticks takes a positive whole number of ticks, and anything else keeps the ported default", async () => {
	const { configFrom } = await import("./config.mjs");
	assert.equal(configFrom("?delta_fail_ticks=9").deltaFailTicks, 9);
	for (const search of ["", "?delta_fail_ticks=0", "?delta_fail_ticks=-3", "?delta_fail_ticks=1.5", "?delta_fail_ticks=six"]) {
		assert.equal(configFrom(search).deltaFailTicks, DEFAULT_DELTA_FAIL_TICKS, search);
	}
	assert.equal(configFrom("?zone=7778&route=0").zone, 7778);
});

test("the page and the bad-internet harness dead-reckon to one horizon, 20 ticks as before", async () => {
	const { PREDICTION_HORIZON_TICKS, SampleClock } = await import("./sample-clock.mjs");
	assert.equal(PREDICTION_HORIZON_TICKS, 20);
	const clock = new SampleClock();
	clock.record(ZONE, GID, 0);
	assert.equal(clock.lagTicks(ZONE, GID, 10_000, TICK_MS), PREDICTION_HORIZON_TICKS);
});

test("a cube whose samples arrive every tick is drawn along its path, never held where the last frame drew it", async () => {
	const view = await viewOf();
	let sampledTick = -1, previousX = -Infinity;
	for (let nowMs = 0; nowMs <= 1000; nowMs += 1000 / 60) {
		while ((sampledTick + 1) * TICK_MS <= nowMs) {
			sampledTick++;
			view.receive(frame({ x: sampledTick * SPEED_UM_PER_TICK }), sampledTick * TICK_MS);
		}
		const x = drawnX(view, nowMs);
		assert.ok(x > previousX, `held at ${x} µm at ${nowMs.toFixed(1)} ms`);
		if (nowMs >= 250) assert.ok(Math.abs(x - predictedX(view, nowMs)) < 1000, `${x - predictedX(view, nowMs)} µm off its path at ${nowMs.toFixed(1)} ms`);
		previousX = x;
	}
	const island = view.meter.report()[ZONE];
	assert.ok(island.corrections > 60, JSON.stringify(island));
	assert.equal(island.snaps, 0);
});

test("a correction exactly at the bound is within it, and one micrometre over it counts as a snap", async () => {
	for (const [overUm, snaps] of [[0, 0], [1, 1]]) {
		const view = await viewOf();
		view.receive(frame({ x: 0 }), 0);
		view.draw(ZONE, GID, 0);
		view.receive(frame({ x: predictedX(view, TICK_MS) - boundAt(SPEED_UM_PER_TICK) - overUm }), TICK_MS);
		const island = view.meter.report()[ZONE];
		assert.deepEqual([island.corrections, island.snaps], [1, snaps], `${overUm} µm over`);
	}
});

test("the bound is at the speed the page predicted with, so a cube that stops dead is within it", async () => {
	const view = await viewOf();
	view.receive(frame({ x: 0 }), 0);
	view.draw(ZONE, GID, 0);
	const stoppedShortUm = 3 * Math.round(SPEED_UM_PER_TICK); // it stopped a tick in, and the page predicted four
	assert.ok(stoppedShortUm > boundAt(0), "the stop must be over the bound at its new speed");
	view.receive(frame({ x: predictedX(view, 4 * TICK_MS) - stoppedShortUm, velocityCode: 0 }), 4 * TICK_MS);
	const island = view.meter.report()[ZONE];
	assert.deepEqual([island.corrections, island.snaps], [1, 0]);
});

test("a correction fades out over 150 ms by the clock from where the cube was drawn, its turn with it, at any frame rate", async () => {
	const { CORRECTION_BLEND_MS } = await import("./blend.mjs");
	assert.equal(CORRECTION_BLEND_MS, 150);
	const drawnAt85Ms = [];
	for (const frameMs of [7, 1000 / 60, 1000 / 30]) {
		const view = await viewOf();
		view.receive(frame({ x: 0, velocityCode: 0 }), 0);
		view.draw(ZONE, GID, 0);
		view.receive(frame({ x: -50000, velocityCode: 0, twist: TWIST_45_DEGREES }), 10);
		const target = view.predicted(ZONE, GID, 10);
		for (let nowMs = 10; nowMs < 200; nowMs += frameMs) {
			const drawn = view.draw(ZONE, GID, nowMs);
			const remaining = Math.max(0, 1 - (nowMs - 10) / CORRECTION_BLEND_MS);
			assert.ok(Math.abs(drawn.posUm[0] - (-50000 + 50000 * remaining)) < 1e-6, `${drawn.posUm[0]} µm at ${nowMs} ms`);
			assert.ok(Math.abs(degreesBetween(drawn.quat, target.quat) - 45 * remaining) < 0.01, `${degreesBetween(drawn.quat, target.quat)}° at ${nowMs} ms`);
		}
		drawnAt85Ms.push(drawnX(view, 85));
	}
	assert.equal(new Set(drawnAt85Ms).size, 1);
});

test("a correction keeps its own 150 ms while the samples after it, which need none, keep arriving", async () => {
	const { CORRECTION_BLEND_MS } = await import("./blend.mjs");
	const view = await viewOf();
	const CORRECTED_TICK = 20;
	const correctedAtMs = CORRECTED_TICK * TICK_MS;
	const checks = new Map([[correctedAtMs + CORRECTION_BLEND_MS / 2, 0.5], [correctedAtMs + CORRECTION_BLEND_MS, 0], [correctedAtMs + 2 * CORRECTION_BLEND_MS, 0]]);
	for (let tick = 0; tick <= 50; tick++) {
		const atMs = tick * TICK_MS;
		for (const [checkMs, remaining] of checks) {
			if (checkMs < atMs - TICK_MS || checkMs >= atMs) continue;
			const drawn = view.draw(ZONE, GID, checkMs), predicted = view.predicted(ZONE, GID, checkMs);
			assert.ok(Math.abs(drawn.posUm[0] - predicted.posUm[0] - 50000 * remaining) < 1, `${drawn.posUm[0] - predicted.posUm[0]} µm left at ${checkMs - correctedAtMs} ms`);
			assert.ok(Math.abs(degreesBetween(drawn.quat, predicted.quat) - 45 * remaining) < 0.01, `${degreesBetween(drawn.quat, predicted.quat)}° left at ${checkMs - correctedAtMs} ms`);
		}
		// Every sample lands where the page predicted it, except one 50 mm behind and turned 45°. A cube
		// another player holds keeps its last turn, so the samples after it need no turn either.
		const predictedXNow = tick === 0 ? 0 : predictedX(view, atMs);
		const corrected = tick >= CORRECTED_TICK;
		view.receive(frame({ x: tick === CORRECTED_TICK ? predictedXNow - 50000 : predictedXNow, twist: corrected ? TWIST_45_DEGREES : 0, owner: 101 }), atMs);
		view.draw(ZONE, GID, atMs);
	}
	assert.equal(view.meter.report()[ZONE].largestErrorUm, 50000);
});

test("a turn correction about another axis while one still fades leaves the cube turned as it was drawn", async () => {
	const view = await viewOf();
	const heldFrame = (rot) => ({ ...frame({ x: 0, velocityCode: 0, owner: 101 }), rot });
	view.receive(heldFrame([0, 0, 0]), 0);
	view.draw(ZONE, GID, 0);
	view.receive(heldFrame([0, 0, TWIST_45_DEGREES]), 10);
	const drawnBefore = view.draw(ZONE, GID, 40).quat;
	view.receive(heldFrame([6000, 0, TWIST_45_DEGREES]), 40);
	const drawnAfter = view.draw(ZONE, GID, 40).quat;
	assert.ok(degreesBetween(drawnBefore, drawnAfter) < 1e-3, `turned ${degreesBetween(drawnBefore, drawnAfter)}°`);
});

test("a hidden page that draws nothing keeps only the corrections still fading, and draws the predicted pose after", async () => {
	const { CORRECTION_BLEND_MS } = await import("./blend.mjs");
	const view = await viewOf();
	view.receive(frame({ x: 0 }), 0);
	view.draw(ZONE, GID, 0);
	let longestFades = 0, atMs = 0;
	for (let tick = 1; tick <= 4000; tick++) { // about a minute of samples, each a micrometre off its prediction
		atMs = tick * TICK_MS;
		view.receive(frame({ x: predictedX(view, atMs) + (tick % 2 ? 1 : -1) }), atMs);
		longestFades = Math.max(longestFades, view.drawnCube(ZONE, GID).fades.length);
	}
	assert.ok(longestFades <= Math.ceil(CORRECTION_BLEND_MS / TICK_MS) + 1, `${longestFades} fades kept`);
	const shownAtMs = atMs + CORRECTION_BLEND_MS;
	assert.deepEqual(view.draw(ZONE, GID, shownAtMs).posUm, view.predicted(ZONE, GID, shownAtMs).posUm);
});

test("a correction longer than 0.5 m jumps, and counts as a snap", async () => {
	const view = await viewOf();
	view.receive(frame({ x: 0, velocityCode: 0 }), 0);
	view.draw(ZONE, GID, 0);
	view.receive(frame({ x: -600000, velocityCode: 0 }), 10);
	assert.equal(drawnX(view, 10), -600000);
	assert.equal(view.meter.report()[ZONE].snaps, 1);
});

test("a clock restart (a RESET) jumps at once, even a short way, and counts as a reset", async () => {
	const view = await viewOf();
	view.receive(frame({ x: 100000, velocityCode: 0, hlc: 30n }), 0);
	view.draw(ZONE, GID, 0);
	let restartedAtMs = null;
	for (let index = 0; index < 20; index++) {
		const nowMs = 20 + index * 16;
		if (view.receive(frame({ x: 0, velocityCode: 0, hlc: 0n }), nowMs) && restartedAtMs === null) restartedAtMs = nowMs;
		view.draw(ZONE, GID, nowMs);
	}
	assert.equal(restartedAtMs, 276);
	assert.equal(drawnX(view, 276), 0);
	const island = view.meter.report()[ZONE];
	assert.deepEqual([island.resets, island.snaps], [1, 0]);
});

test("a correction is the prediction's own error, so one still fading does not add to the next", async () => {
	const view = await viewOf();
	view.receive(frame({ x: 0 }), 0);
	view.draw(ZONE, GID, 0);
	const nearBoundUm = Math.round(0.9 * boundAt(SPEED_UM_PER_TICK));
	view.receive(frame({ x: predictedX(view, TICK_MS) - nearBoundUm }), TICK_MS);
	const drawnBeforeUm = drawnX(view, 2 * TICK_MS);
	view.receive(frame({ x: predictedX(view, 2 * TICK_MS) - nearBoundUm }), 2 * TICK_MS);
	assert.ok(Math.abs(drawnX(view, 2 * TICK_MS) - drawnBeforeUm) < 1e-6, "the second correction jumped");
	const island = view.meter.report()[ZONE];
	assert.deepEqual([island.corrections, island.snaps], [2, 0]);
});

test("the first reveal, a cube the page let go of, and the first sample after a reconnect count nothing", async () => {
	const view = await viewOf();
	view.receive(frame({ x: 50000, velocityCode: 0 }), 0);
	view.receive(frame({ x: 0, velocityCode: 0 }), 10); // two samples before the cube is first drawn
	assert.equal(drawnX(view, 15), 0);
	view.receive(frame({ x: 100000, velocityCode: 0, hlc: 6n }), 40, true); // the page holds it
	view.handOver(ZONE, GID, { posUm: [300000, 250000, 0], quat: IDENTITY }); // and lets go 0.3 m on
	assert.equal(drawnX(view, 50), 300000, "a hand-over must not jump");
	view.receive(frame({ x: 0, velocityCode: 0, hlc: 7n }), 60);
	view.draw(ZONE, GID, 300);
	view.handOverAll(); // the session dropped, and the island moved on while it was down
	view.receive(frame({ x: 3_000_000, velocityCode: 0, hlc: 8n }), 5000);
	assert.equal(view.meter.report()[ZONE], undefined, JSON.stringify(view.meter.report()));
	assert.equal(drawnX(view, 5000), 3_000_000);
	view.receive(frame({ x: 3_000_000, velocityCode: 0, hlc: 8n }), 5020);
	assert.equal(view.meter.report()[ZONE].corrections, 1, "the next sample is counted again");
});

test("a cube the page let go of when its session dropped fades from where the page held it once the session is back", async () => {
	const view = await viewOf();
	view.receive(frame({ x: 0, velocityCode: 0 }), 0);
	view.draw(ZONE, GID, 0);
	view.handOver(ZONE, GID, { posUm: [200000, 250000, 0], quat: IDENTITY }); // the drop reverts the page's hold
	view.handOverAll(); // the session is back, and no frame was drawn in between
	assert.equal(drawnX(view, 1000), 200000);
});

test("the meter reports each island's corrections, snaps and largest correction against its bound", async () => {
	const view = await viewOf();
	view.receive(frame({ x: 0 }), 0);
	view.draw(ZONE, GID, 0);
	view.receive(frame({ x: predictedX(view, TICK_MS) - 12345 }), TICK_MS);
	view.receive(frame({ x: predictedX(view, 2 * TICK_MS) - 500 }), 2 * TICK_MS);
	view.receive(frame({ x: 0, zone: OTHER_ZONE }), 0);
	view.draw(OTHER_ZONE, GID, 0);
	view.receive(frame({ x: predictedX(view, TICK_MS, OTHER_ZONE) - 400000, zone: OTHER_ZONE }), TICK_MS);
	const report = view.meter.report();
	assert.deepEqual(report[ZONE], { corrections: 2, snaps: 0, resets: 0, largestErrorUm: 12345, boundAtLargestUm: boundAt(SPEED_UM_PER_TICK) });
	assert.deepEqual([report[OTHER_ZONE].corrections, report[OTHER_ZONE].snaps], [1, 1]);
});

await run();
