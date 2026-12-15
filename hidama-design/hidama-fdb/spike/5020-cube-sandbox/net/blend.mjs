// How the page draws a cube from the feed: the pose its last sample predicts, plus a correction that fades.
// When a sample arrives, its correction is the prediction's own error: the previous sample's pose minus the
// new one's, both for that instant, so the cube stays where it was drawn and a moving cube is never held
// back. The error is held to the predictive BVH ghost bound at δ_fail and at the speed the page predicted
// with, where the ghost window starts (Formula.lean); over it on any axis it counts as a snap. Each
// correction fades out over CORRECTION_BLEND_MS by the clock, unless the cube would be drawn more than
// TELEPORT_UM from its sample or its clock restarted (a RESET): then it jumps. Poses are { posUm, quat }
// in the wire frame.

import { CUBE_A_HALF_UM_PER_TICK2, ghostBound } from "./ghost-bound.mjs";
import { inverseQuaternion, multiplyQuaternions, slerpQuaternions } from "./rot.mjs";

export const CORRECTION_BLEND_MS = 150;
// The page drew a longer correction as a jump before the bound, and still does.
export const TELEPORT_UM = 500000;
export const Correction = Object.freeze({ withinBound: "withinBound", snap: "snap", reset: "reset" });

const AXES = [0, 1, 2];
const IDENTITY = Object.freeze({ x: 0, y: 0, z: 0, w: 1 });
const boundOfAxisUm = (speedUmPerTick, deltaTicks) =>
	ghostBound(Math.round(Math.abs(speedUmPerTick)), CUBE_A_HALF_UM_PER_TICK2, deltaTicks);
const remainingOf = (fade, nowMs) => 1 - Math.min(1, Math.max(0, (nowMs - fade.startedAtMs) / CORRECTION_BLEND_MS));

export class FreezeMeter {
	constructor() { this.islands = new Map(); }

	classify(zone, errorUm, speedUmPerTick, { deltaTicks, restarted }) {
		let island = this.islands.get(zone);
		if (!island) {
			island = { corrections: 0, snaps: 0, resets: 0, largestErrorUm: 0, boundAtLargestUm: 0 };
			this.islands.set(zone, island);
		}
		if (restarted) {
			island.resets++;
			return Correction.reset;
		}
		island.corrections++;
		const errorOfAxisUm = AXES.map((axis) => Math.round(Math.abs(errorUm[axis])));
		const boundOfAxis = AXES.map((axis) => boundOfAxisUm(speedUmPerTick[axis], deltaTicks));
		const kind = AXES.some((axis) => BigInt(errorOfAxisUm[axis]) > boundOfAxis[axis]) ? Correction.snap : Correction.withinBound;
		if (kind === Correction.snap) island.snaps++;
		const worstAxis = AXES.reduce((worst, axis) => (errorOfAxisUm[axis] > errorOfAxisUm[worst] ? axis : worst), 0);
		if (errorOfAxisUm[worstAxis] > island.largestErrorUm) {
			island.largestErrorUm = errorOfAxisUm[worstAxis];
			island.boundAtLargestUm = Number(boundOfAxis[worstAxis]);
		}
		return kind;
	}

	report() { return Object.fromEntries([...this.islands].map(([zone, island]) => [zone, { ...island }])); }
}

export class DrawnCube {
	constructor() {
		this.fades = []; // { offsetUm, turn, startedAtMs }, oldest first
		this.lastDrawn = null;
		this.handedOverFrom = null;
		this.counting = true;
	}

	/** A sample arrived at `nowMs`: `before` is the pose the previous sample predicts for then, `after` the new one's. */
	correct(before, after, nowMs, { zone, meter, deltaTicks, speedUmPerTick, restarted }) {
		const errorUm = AXES.map((axis) => before.posUm[axis] - after.posUm[axis]);
		const kind = this.counting ? meter.classify(zone, errorUm, speedUmPerTick, { deltaTicks, restarted }) : null;
		this.counting = true;
		// Only the new error gets a fresh CORRECTION_BLEND_MS; what was already fading keeps its deadline.
		this.dropFinishedFades(nowMs);
		const drawnBefore = this.poseAt(before, nowMs);
		if (restarted || this.tooFar(drawnBefore, after)) this.fades = [];
		else this.fades.push({ offsetUm: errorUm, turn: multiplyQuaternions(before.quat, inverseQuaternion(after.quat)), startedAtMs: nowMs });
		return kind;
	}

	// Samples keep arriving while a hidden page draws nothing, so each sample drops the finished fades.
	dropFinishedFades(nowMs) { this.fades = this.fades.filter((fade) => remainingOf(fade, nowMs) > 0); }

	// The page drew the cube itself until now (its own hold, or a scene frozen while the session was down):
	// the next draw fades from `pose`, and the next sample's correction is not counted.
	handOver(pose = this.handedOverFrom ?? this.lastDrawn) {
		this.handedOverFrom = pose;
		this.counting = false;
	}

	/** Where to draw the cube at `nowMs`, given the pose its last sample predicts for then. */
	draw(target, nowMs) {
		if (this.handedOverFrom) {
			const from = this.handedOverFrom;
			this.fades = this.tooFar(from, target) ? [] : [{
				offsetUm: AXES.map((axis) => from.posUm[axis] - target.posUm[axis]),
				turn: multiplyQuaternions(from.quat, inverseQuaternion(target.quat)), startedAtMs: nowMs,
			}];
			this.handedOverFrom = null;
		}
		this.lastDrawn = this.poseAt(target, nowMs);
		return this.lastDrawn;
	}

	tooFar(drawn, target) { return Math.hypot(...AXES.map((axis) => drawn.posUm[axis] - target.posUm[axis])) > TELEPORT_UM; }

	// Each fade's turn sits nearer the target than the older ones, so a new one leaves the drawn turn as it was.
	poseAt(target, nowMs) {
		const posUm = [...target.posUm];
		let quat = target.quat;
		for (let index = this.fades.length - 1; index >= 0; index--) {
			const fade = this.fades[index], remaining = remainingOf(fade, nowMs);
			if (remaining === 0) continue;
			for (const axis of AXES) posUm[axis] += fade.offsetUm[axis] * remaining;
			quat = multiplyQuaternions(slerpQuaternions(IDENTITY, fade.turn, remaining), quat);
		}
		return { posUm, quat };
	}
}
