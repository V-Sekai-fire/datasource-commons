// When each cube last got an authoritative sample, so the renderer can tell how many ticks to
// dead-reckon past it. Lives here, not in index.html, so node can test it. Keyed exactly as the feed
// is, by (island zone, gid), because gids repeat across islands.

import { SandboxState } from "./reconcile.mjs";

// How far past its last sample the page dead-reckons a cube; past it the cube holds.
export const PREDICTION_HORIZON_TICKS = 20;

export class SampleClock {
	constructor() { this.sampledAtMs = new Map(); }

	record(zone, gid, nowMs) { this.sampledAtMs.set(SandboxState.key(zone, gid), nowMs); }

	// Whole ticks since the last sample, clamped to [0, maxTicks]; a cube never sampled reads as stale.
	lagTicks(zone, gid, nowMs, tickMs, maxTicks = PREDICTION_HORIZON_TICKS) {
		const sampledAt = this.sampledAtMs.get(SandboxState.key(zone, gid)) ?? 0;
		return Math.min(maxTicks, Math.max(0, Math.round((nowMs - sampledAt) / tickMs)));
	}
}
