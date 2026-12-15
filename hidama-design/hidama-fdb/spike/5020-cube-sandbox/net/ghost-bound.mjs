// The predictive BVH ghost bound, ported once for the client from PredictiveBvh (MIT, K. S. Ernest
// (iFire) Lee; V-Sekai-fire contract-spatial-oracle): `ghostBound` from core/Formula.lean and
// `perNeighborLatencyTicks` from core/Resources.lean. Integer micrometres and ticks. The Lean
// `simTickHz` (20) is a parameter here, because hidama ticks at 64 Hz.

import { TICK_HZ } from "./held-cube-prediction.mjs";

/** Formula.lean `ghostBound v a_half δ = v·δ + A_half·δ²`: how far a body can move in δ ticks, in µm. */
export function ghostBound(speedUmPerTick, aHalfUmPerTick2, deltaTicks) {
	const delta = BigInt(deltaTicks);
	return BigInt(speedUmPerTick) * delta + BigInt(aHalfUmPerTick2) * delta * delta;
}

/** Resources.lean `latencyTicksFloor`: 100 ms at any tick rate, at least one tick. */
export function latencyTicksFloor(hz) {
	return Math.max(Math.floor(hz / 10), 1);
}

/** Resources.lean `perNeighborLatencyTicks`: ⌈rtt·Hz/1000⌉ plus a one-tick drain margin, floored. */
export function perNeighborLatencyTicks(rttMs, hz) {
	const rttTicks = Math.floor((rttMs * hz + 999) / 1000);
	return Math.max(rttTicks + 1, latencyTicksFloor(hz));
}

/** Formula.lean's stored `A_half = ⌈½·|a| / tickHz²⌉`, from an acceleration in µm/s². */
export function aHalfOf(accelerationUmPerS2, hz) {
	const twiceHzSquared = 2 * hz * hz;
	return Math.floor((Math.abs(accelerationUmPerS2) + twiceHzSquared - 1) / twiceHzSquared);
}

// A free cube accelerates at most at gravity; a contact can exceed it.
export const CUBE_ACCELERATION_CEILING_UM_PER_S2 = 9810000;
export const CUBE_A_HALF_UM_PER_TICK2 = aHalfOf(CUBE_ACCELERATION_CEILING_UM_PER_S2, TICK_HZ);

// δ_fail until the lab measures it: the ported localhost latency, 6 ticks at 64 Hz.
export const DEFAULT_DELTA_FAIL_TICKS = perNeighborLatencyTicks(0, TICK_HZ);
