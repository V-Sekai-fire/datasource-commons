// The authority's prediction of a cube this page holds, kept on the page so a push goes up only when it
// is needed. Between pushes the authority dead-reckons the hold with the same integer predictor as the
// page (predict.mjs dispUm) over per-tick velocity samples, and holds the last rotation codes. The page
// pushes when the true pose leaves that prediction, at least every KEYFRAME_TICKS, and once the GRAB commits.

import { V_MAX_UM_PER_TICK } from "./entity-packet.mjs";
import { predictPosUm } from "./predict.mjs";

export const TICK_HZ = 64;
const TICK_MS = 1000 / TICK_HZ;
// Starting values; the authority's dead-reckoning gate pins the numbers.
export const POSITION_EPSILON_UM = 1000n;
export const ROTATION_EPSILON_CODES = 52; // about 0.3 degrees
// A keyframe even with no divergence keeps a late joiner and the hold lease (500 ms) fed.
export const KEYFRAME_INTERVAL_MS = 250;
export const KEYFRAME_TICKS = Math.round((KEYFRAME_INTERVAL_MS * TICK_HZ) / 1000);

const AT_REST = [0, 0, 0];
const wrapInt16 = (code) => ((((code + 32768) % 65536) + 65536) % 65536) - 32768;

// The page's tick at `nowMs` (performance.now()). Lag is counted in whole ticks on each end.
export const tickAt = (nowMs) => Math.floor(nowMs / TICK_MS);
// A push's tick on the wire counts the same ticks from 1, because 0 means the push is not stamped.
export const pushTickAt = (nowMs) => BigInt(tickAt(nowMs) + 1);

// A frame lands anywhere inside a tick, and the prediction, like the authority's sample a push corrects,
// is for the tick's start. The hand's position at `nowMs` (µm per axis) moved back along its velocity
// (µm per second) to the start of its tick: never forward, and by less than one tick.
export function positionAtTickStartUm(positionUm, velocityUmPerSecond, nowMs) {
	const secondsIntoTick = (nowMs - tickAt(nowMs) * TICK_MS) / 1000;
	return positionUm.map((value, axis) => BigInt(Math.round(value - velocityUmPerSecond[axis] * secondsIntoTick)));
}

export class HeldCubePrediction {
	// A GRAB is on its way. The authority denies pushes until it commits, so none is due before then.
	constructor() { this.committed = false; }

	// The authority reset the hold when the GRAB committed: every sample is the grab pose at rest. The
	// grab push is due at once, and lands after the reset.
	grabCommitted(tick, posUm, rotCodes) {
		this.committed = true;
		this.correctedTick = tick;
		this.basePosUm = posUm.map((value) => BigInt(value));
		this.velocitySamples = [AT_REST, AT_REST, AT_REST]; // ticks correctedTick-2, -1, correctedTick
		this.rotCodes = [...rotCodes];
		this.grabPushOwed = true;
	}

	predictedPosUm(tick) {
		const [older, previous, newest] = this.velocitySamples;
		const lag = Math.max(0, tick - this.correctedTick);
		return [0, 1, 2].map((axis) =>
			predictPosUm(this.basePosUm[axis], older[axis], previous[axis], newest[axis], newest[axis], lag, V_MAX_UM_PER_TICK));
	}

	pushDue(tick, posUm, rotCodes) {
		if (!this.committed) return false;
		if (this.grabPushOwed || tick - this.correctedTick >= KEYFRAME_TICKS) return true;
		const predicted = this.predictedPosUm(tick);
		const distanceSquared = [0, 1, 2].reduce((sum, axis) => sum + (BigInt(posUm[axis]) - predicted[axis]) ** 2n, 0n);
		if (distanceSquared > POSITION_EPSILON_UM * POSITION_EPSILON_UM) return true;
		const rotationStep = [rotCodes[0] - this.rotCodes[0], rotCodes[1] - this.rotCodes[1], wrapInt16(rotCodes[2] - this.rotCodes[2])];
		return rotationStep.some((step) => Math.abs(step) > ROTATION_EPSILON_CODES);
	}

	// A push at `tick` corrects that tick's sample. A tick with no push carried the newest velocity.
	correct(tick, posUm, velCodes, rotCodes) {
		const [older, previous, newest] = this.velocitySamples;
		switch (Math.min(tick - this.correctedTick, 3)) {
			case 0: this.velocitySamples = [older, previous, [...velCodes]]; break;
			case 1: this.velocitySamples = [previous, newest, [...velCodes]]; break;
			default: this.velocitySamples = [newest, newest, [...velCodes]]; break;
		}
		this.correctedTick = tick;
		this.basePosUm = posUm.map((value) => BigInt(value));
		this.rotCodes = [...rotCodes];
		this.grabPushOwed = false;
	}
}
