// Gates for sending a held cube's pose only when the authority's prediction of it is wrong. The page and
// the authority dead-reckon a hold with the same integer predictor, so a cube held still or moving
// steadily sends a keyframe every 250 ms, not a push every tick, at any frame rate. A cube another player
// holds keeps its last orientation between samples, as the authority keeps the last pushed codes.
// Run: node net/divergence-gate.mjs

import assert from "node:assert/strict";
import { suite } from "./check.mjs";
import { V_MAX_UM_PER_TICK } from "./entity-packet.mjs";
import { predictPosUm } from "./predict.mjs";

const { test, run } = suite("divergence gate");

const RAW_MAX = 32767n;
const wrapInt16 = (code) => ((((code + 32768) % 65536) + 65536) % 65536) - 32768;
const rdiv = (n, d) => (n >= 0n ? (2n * n + d) / (2n * d) : -((-2n * n + d) / (2n * d)));
const distanceSquared = (a, b) => [0, 1, 2].reduce((sum, axis) => sum + (BigInt(a[axis]) - BigInt(b[axis])) ** 2n, 0n);

// Holds a cube for `ticks`, with `poseAt(tick)` its true pose { posUm, velCodes, rotCodes }. The page
// decides each push; the authority's copy gets exactly those pushes. Returns the push ticks and the
// worst distance between the authority's prediction and the true position.
async function hold(ticks, poseAt) {
	const { HeldCubePrediction } = await import("./held-cube-prediction.mjs");
	const start = poseAt(0);
	const page = new HeldCubePrediction();
	const authority = new HeldCubePrediction();
	page.grabCommitted(0, start.posUm, start.rotCodes);
	authority.grabCommitted(0, start.posUm, start.rotCodes);
	const pushes = [];
	let worstSquared = 0n;
	for (let tick = 0; tick < ticks; tick++) {
		const { posUm, velCodes, rotCodes } = poseAt(tick);
		if (page.pushDue(tick, posUm, rotCodes)) {
			page.correct(tick, posUm, velCodes, rotCodes);
			authority.correct(tick, posUm, velCodes, rotCodes);
			pushes.push(tick);
		}
		const squared = distanceSquared(authority.predictedPosUm(tick), posUm);
		if (squared > worstSquared) worstSquared = squared;
	}
	return { pushes, worstUm: Math.sqrt(Number(worstSquared)) };
}

const STILL = { posUm: [100000n, 1200000n, -300000n], velCodes: [0, 0, 0], rotCodes: [120, -40, 900] };

test("a cube held still sends the grab push and then only a keyframe every 250 ms", async () => {
	const { pushes } = await hold(64, () => STILL);
	assert.deepEqual(pushes, [0, 16, 32, 48], "one second held still");
});

test("steady motion sends only keyframes once the samples carry its velocity", async () => {
	const { POSITION_EPSILON_UM, KEYFRAME_TICKS } = await import("./held-cube-prediction.mjs");
	const velocityCode = 2000; // about 1.9 m/s along x
	const poseAt = (tick) => ({
		posUm: [STILL.posUm[0] + rdiv(BigInt(tick * velocityCode) * BigInt(V_MAX_UM_PER_TICK), RAW_MAX), STILL.posUm[1], STILL.posUm[2]],
		velCodes: [velocityCode, 0, 0],
		rotCodes: STILL.rotCodes,
	});
	const { pushes, worstUm } = await hold(128, poseAt);
	const secondSecond = pushes.filter((tick) => tick >= 64);
	assert.equal(secondSecond.length, 4, `pushes ${pushes.join(",")}`);
	assert.ok(secondSecond.every((tick, index) => index === 0 || tick - secondSecond[index - 1] === KEYFRAME_TICKS), `pushes ${pushes.join(",")}`);
	assert.ok(worstUm <= Number(POSITION_EPSILON_UM), `the authority strayed ${worstUm} um`);
});

test("the authority's prediction never strays more than the threshold from a curving hand", async () => {
	const { POSITION_EPSILON_UM } = await import("./held-cube-prediction.mjs");
	const radiusUm = 300000, turnsPerTick = 0.5 / 64; // half a turn a second
	const umPerTickPerCode = V_MAX_UM_PER_TICK / Number(RAW_MAX);
	const poseAt = (tick) => {
		const angle = 2 * Math.PI * turnsPerTick * tick;
		const speed = radiusUm * 2 * Math.PI * turnsPerTick;
		return {
			posUm: [BigInt(Math.round(radiusUm * Math.cos(angle))), STILL.posUm[1], BigInt(Math.round(radiusUm * Math.sin(angle)))],
			velCodes: [Math.round((-speed * Math.sin(angle)) / umPerTickPerCode), 0, Math.round((speed * Math.cos(angle)) / umPerTickPerCode)],
			rotCodes: STILL.rotCodes,
		};
	};
	const { pushes, worstUm } = await hold(256, poseAt);
	assert.ok(worstUm <= Number(POSITION_EPSILON_UM), `the authority strayed ${worstUm} um`);
	assert.ok(pushes.length < 256, `${pushes.length} pushes in 256 ticks`);
});

test("a spin pushes when the rotation leaves the last pushed codes, across the twist wrap too", async () => {
	const { ROTATION_EPSILON_CODES } = await import("./held-cube-prediction.mjs");
	const step = 10;
	const poseAt = (tick) => ({ ...STILL, rotCodes: [STILL.rotCodes[0], STILL.rotCodes[1], wrapInt16(32700 + step * tick)] });
	const { pushes } = await hold(64, poseAt);
	const every = Math.floor(ROTATION_EPSILON_CODES / step) + 1;
	assert.deepEqual(pushes, Array.from({ length: Math.ceil(64 / every) }, (_, index) => index * every));
});

test("a push corrects its tick's sample, and a tick with no push carries the newest velocity", async () => {
	const { HeldCubePrediction } = await import("./held-cube-prediction.mjs");
	const prediction = new HeldCubePrediction();
	prediction.grabCommitted(0, STILL.posUm, STILL.rotCodes);
	const samples = [[300, 0, 0], [500, 10, 0], [700, 20, -5], [900, 30, -5]];
	prediction.correct(1, [1n, 2n, 3n], samples[0], STILL.rotCodes); // the next tick: shift
	prediction.correct(2, [4n, 5n, 6n], samples[1], STILL.rotCodes);
	prediction.correct(5, [7n, 8n, 9n], samples[2], STILL.rotCodes); // after a gap: both carry tick 2's
	prediction.correct(5, [10n, 11n, 12n], samples[3], STILL.rotCodes); // the same tick: replace
	const expected = [0, 1, 2].map((axis) =>
		predictPosUm([10n, 11n, 12n][axis], samples[1][axis], samples[1][axis], samples[3][axis], samples[3][axis], 4, V_MAX_UM_PER_TICK));
	assert.deepEqual(prediction.predictedPosUm(9), expected);
	const shifted = new HeldCubePrediction();
	shifted.grabCommitted(0, STILL.posUm, STILL.rotCodes);
	shifted.correct(1, [0n, 0n, 0n], samples[0], STILL.rotCodes);
	shifted.correct(2, [0n, 0n, 0n], samples[1], STILL.rotCodes);
	shifted.correct(3, [0n, 0n, 0n], samples[2], STILL.rotCodes);
	assert.deepEqual(shifted.predictedPosUm(6), [0, 1, 2].map((axis) =>
		predictPosUm(0n, samples[0][axis], samples[1][axis], samples[2][axis], samples[2][axis], 3, V_MAX_UM_PER_TICK)));
});

test("no push goes up before the authority accepts the grab, and the grab push goes up right after", async () => {
	const { HeldCubePrediction } = await import("./held-cube-prediction.mjs");
	const prediction = new HeldCubePrediction();
	assert.equal(prediction.pushDue(3, STILL.posUm, STILL.rotCodes), false,
		"the authority denies a push before GRAB commits, and its reset at the commit would undo it");
	prediction.grabCommitted(5, STILL.posUm, STILL.rotCodes);
	assert.equal(prediction.pushDue(5, STILL.posUm, STILL.rotCodes), true);
});

// Runs the page's loop on a frame clock: the pose pacer picks the frames that send, and each of them
// samples a hand moving at `speedUmPerSecond` along x at the frame's own time, anywhere inside a tick.
async function holdOnFrames(framesPerSecond, speedUmPerSecond) {
	const { HeldCubePrediction, TICK_HZ, tickAt, positionAtTickStartUm } = await import("./held-cube-prediction.mjs");
	const { PosePacer } = await import("./pose-pacer.mjs");
	const pacer = new PosePacer(1 / TICK_HZ);
	const frameMs = 1000 / framesPerSecond, startMs = 1000.3;
	const velocityUmPerSecond = [speedUmPerSecond, 0, 0];
	const velCodes = [Math.round((speedUmPerSecond / TICK_HZ / V_MAX_UM_PER_TICK) * Number(RAW_MAX)), 0, 0];
	const handUm = (nowMs) => [Number(STILL.posUm[0]) + (speedUmPerSecond * (nowMs - startMs)) / 1000, Number(STILL.posUm[1]), Number(STILL.posUm[2])];
	const page = new HeldCubePrediction();
	const authority = new HeldCubePrediction();
	const grabPose = positionAtTickStartUm(handUm(startMs), velocityUmPerSecond, startMs);
	page.grabCommitted(tickAt(startMs), grabPose, STILL.rotCodes);
	authority.grabCommitted(tickAt(startMs), grabPose, STILL.rotCodes);
	const pushesInSecondSecond = [];
	let worstSquared = 0n;
	for (let frame = 0; frame < 2 * framesPerSecond; frame++) {
		const nowMs = startMs + frame * frameMs;
		if (frame > 0 && !pacer.due(frameMs / 1000)) continue;
		const tick = tickAt(nowMs);
		const posUm = positionAtTickStartUm(handUm(nowMs), velocityUmPerSecond, nowMs);
		if (page.pushDue(tick, posUm, STILL.rotCodes)) {
			page.correct(tick, posUm, velCodes, STILL.rotCodes);
			authority.correct(tick, posUm, velCodes, STILL.rotCodes);
			if (frame >= framesPerSecond) pushesInSecondSecond.push(tick);
		}
		const handAtTickStartUm = handUm((tick * 1000) / TICK_HZ).map((value) => BigInt(Math.round(value)));
		const squared = distanceSquared(authority.predictedPosUm(tick), handAtTickStartUm);
		if (squared > worstSquared) worstSquared = squared;
	}
	return { pushesInSecondSecond, worstUm: Math.sqrt(Number(worstSquared)) };
}

test("a steady hand drawn at 60 or 120 frames a second sends only keyframes", async () => {
	const { POSITION_EPSILON_UM } = await import("./held-cube-prediction.mjs");
	for (const framesPerSecond of [60, 120]) {
		for (const speedUmPerSecond of [500000, 1000000]) {
			const { pushesInSecondSecond, worstUm } = await holdOnFrames(framesPerSecond, speedUmPerSecond);
			const label = `${framesPerSecond} fps at ${speedUmPerSecond / 1e6} m/s`;
			assert.ok(pushesInSecondSecond.length <= 4, `${label}: ${pushesInSecondSecond.length} pushes in the second second`);
			assert.ok(worstUm <= Number(POSITION_EPSILON_UM), `${label}: the authority strayed ${worstUm} um`);
		}
	}
});

test("a frame's pose is moved back to its tick's start, never forward and by less than a tick", async () => {
	const { TICK_HZ, tickAt, positionAtTickStartUm } = await import("./held-cube-prediction.mjs");
	const tickMs = 1000 / TICK_HZ;
	assert.equal(tickAt(10 * tickMs), 10);
	assert.equal(tickAt(11 * tickMs - 0.001), 10);
	assert.deepEqual(positionAtTickStartUm([5000, 0, -5000], [1000000, 0, -1000000], 10 * tickMs), [5000n, 0n, -5000n]);
	assert.deepEqual(positionAtTickStartUm([5000, 0, 0], [1000000, 0, 0], 10 * tickMs + 10), [-5000n, 0n, 0n]);
	const nearlyATick = positionAtTickStartUm([0, 0, 0], [1000000, 0, 0], 11 * tickMs - 0.001)[0];
	assert.ok(nearlyATick <= 0n && nearlyATick > -15625n, `moved ${nearlyATick} um at 1 m/s`);
});

test("a cube another player holds keeps its last orientation between samples", async () => {
	const { SandboxState } = await import("./reconcile.mjs");
	const { codesToQuat } = await import("./rot.mjs");
	const { Class } = await import("./entity-packet.mjs");
	const feed = new SandboxState();
	// The authority holds the last pushed codes, so its samples read R, R, R, R' around a push.
	const history = [[200, -100, 1500], [200, -100, 1500], [200, -100, 1500], [400, -200, 3000]];
	for (const [index, rot] of history.entries()) {
		feed.ingest({ gid: 4, subIndex: 7777, posUm: [0n, 0n, 0n], vel: [1000, 0, 0], accel: [0, 0, 0], hlc: BigInt(index + 1),
			classOwner: (Class.prop << 24) | 0x00abcd, rot, payload: new Uint8Array(0) });
	}
	const last = history.at(-1);
	assert.deepEqual(feed.get(7777, 4).predict(5).quat, codesToQuat(last[0], last[1], last[2]),
		"extrapolating the jump at a push overshoots what the authority holds");
});

await run();
