// Gates for a remote cube's orientation between STATE samples. The page predicts it with the integer
// spherical makima of contract-entity-packet, copied unchanged into net/entity_predict_rot.mjs with its
// golden vectors, so the page and the authority can agree on the codes exactly. No float predictor runs.
// Run: node net/rotation-gate.mjs

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { suite } from "./check.mjs";

const { test, run } = suite("rotation gate");

const ZONE = 7777, GID = 3, LAGS = [1, 2, 4, 6, 16];
const CODE_RADIANS = Math.PI / 32767;
const goldenRows = () => readFileSync(new URL("./predict_rot_golden.csv", import.meta.url), "utf8")
	.trim().split("\n").slice(1).map((row) => row.split(",").map(Number));
// A golden row's samples s3 (oldest) to s0, then its spacings d3, d2, d1 and its lag.
const rowArguments = (row) => [row.slice(0, 3), row.slice(3, 6), row.slice(6, 9), row.slice(9, 12), ...row.slice(12, 16)];
const rowsMissed = (predictRotCodes) => goldenRows().filter((row) => predictRotCodes(...rowArguments(row)).join(",") !== row.slice(16).join(","));
const sameQuat = (a, b) => a.x === b.x && a.y === b.y && a.z === b.z && a.w === b.w;

// One STATE sample of a moving cube (its velocity is outside the rest deadzone) with these rot codes.
const sample = (rot) => ({ subIndex: ZONE, gid: GID, hlc: 1n, classOwner: 0, posUm: [0n, 300000n, 0n], vel: [1000, 0, 0], rot });

// The rot codes of `count` cubes, each spinning about a random axis at up to 0.05 rad a tick, at ticks 0 to 3.
function spins(quatToCodes, count, seed) {
	let state = BigInt(seed);
	const random = () => { state = (state * 6364136223846793005n + 1442695040888963407n) & ((1n << 64n) - 1n); return Number(state >> 11n) / 2 ** 53; };
	const axisAngle = (axis, angle) => {
		const scale = Math.sin(angle / 2) / Math.hypot(...axis);
		return { x: axis[0] * scale, y: axis[1] * scale, z: axis[2] * scale, w: Math.cos(angle / 2) };
	};
	const multiply = (a, b) => ({
		x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y, y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
		z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w, w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
	});
	return Array.from({ length: count }, () => {
		const start = axisAngle([random() - 0.5, random() - 0.5, random() - 0.5], random() * 2 * Math.PI);
		const axis = [random() - 0.5, random() - 0.5, random() - 0.5], rate = random() * 0.05;
		return [0, 1, 2, 3].map((tick) => quatToCodes(multiply(start, axisAngle(axis, rate * tick))));
	});
}

test("the copied kernel gives every golden row's codes", async () => {
	const { predictRotCodes } = await import("./entity_predict_rot.mjs");
	assert.equal(goldenRows().length, 512);
	const missed = rowsMissed(predictRotCodes);
	assert.equal(missed.length, 0, `${missed.length} rows differ, the first is ${missed[0]}`);
});

test("a kernel whose codes truncate instead of rounding fails the golden rows", async () => {
	const plants = [
		["rdiv(atan2(y, w), TWIST_HALF_ANGLE_PER_CODE)", "atan2(y, w) / TWIST_HALF_ANGLE_PER_CODE"],
		["rdiv(halfSwing * SWING_CODE_MAX * axis, denominator)", "(halfSwing * SWING_CODE_MAX * axis) / denominator"],
	];
	let planted = readFileSync(new URL("./entity_predict_rot.mjs", import.meta.url), "utf8");
	for (const [rounding, truncation] of plants) {
		assert.ok(planted.includes(rounding), `the kernel no longer has ${rounding}`);
		planted = planted.replace(rounding, truncation);
	}
	const { predictRotCodes } = await import(`data:text/javascript,${encodeURIComponent(planted)}`);
	assert.ok(rowsMissed(predictRotCodes).length > 0, "the golden rows cannot tell a truncating kernel from the real one");
});

test("a remote cube's orientation is the kernel's prediction", async () => {
	const { SandboxState } = await import("./reconcile.mjs");
	const { predictRotCodes } = await import("./entity_predict_rot.mjs");
	const { quatToCodes, codesToQuat } = await import("./rot.mjs");
	let differ = 0;
	for (const history of spins(quatToCodes, 200, 0x5eed)) {
		const state = new SandboxState();
		for (const rot of history) state.ingest(sample(rot));
		for (const lag of LAGS) {
			const expected = codesToQuat(...predictRotCodes(...history, 1, 1, 1, lag));
			if (!sameQuat(state.get(ZONE, GID).predict(lag).quat, expected)) differ++;
		}
	}
	assert.equal(differ, 0, `${differ} of ${200 * LAGS.length} predictions are not the kernel's`);
});

test("a cube with fewer than four samples is not predicted from samples it does not have", async () => {
	const { SandboxState } = await import("./reconcile.mjs");
	const { predictRotCodes } = await import("./entity_predict_rot.mjs");
	const { codesToQuat } = await import("./rot.mjs");
	const history = [[1200, -300, 4000], [1300, -280, 4400], [1420, -250, 4790]];
	const state = new SandboxState();
	state.ingest(sample(history[0]));
	assert.deepEqual(state.get(ZONE, GID).predict(6).quat, codesToQuat(...history[0]), "one sample: the cube holds it");
	// Any codes can stand in for the samples that do not exist; the kernel must not read them.
	const standIns = [[9000, 9000, -9000], [-7000, 5000, 3000]];
	for (const [count, spacings] of [[2, [0, 0, 1]], [3, [0, 1, 1]]]) {
		state.ingest(sample(history[count - 1]));
		const samples = [...standIns, ...history.slice(0, count)].slice(-4);
		const expected = codesToQuat(...predictRotCodes(...samples, ...spacings, 6));
		assert.deepEqual(state.get(ZONE, GID).predict(6).quat, expected, `${count} samples`);
	}
});

test("the prediction stays within 2 codes of the float spherical makima it replaces", async () => {
	const { SandboxState } = await import("./reconcile.mjs");
	const { quatToCodes, codesToQuat, predictRotCodes: floatPredictRotCodes } = await import("./rot.mjs");
	let furthest = 0;
	for (const history of spins(quatToCodes, 300, 0xf10a7)) {
		const state = new SandboxState();
		for (const rot of history) state.ingest(sample(rot));
		for (const lag of LAGS) {
			const a = state.get(ZONE, GID).predict(lag).quat, b = codesToQuat(...floatPredictRotCodes(...history, lag));
			const dot = Math.min(1, Math.abs(a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w));
			furthest = Math.max(furthest, (2 * Math.acos(dot)) / CODE_RADIANS);
		}
	}
	console.log(`       the furthest prediction is ${furthest.toFixed(2)} codes from the float makima`);
	assert.ok(furthest <= 2, `${furthest.toFixed(2)} codes from the float makima`);
});

await run();
