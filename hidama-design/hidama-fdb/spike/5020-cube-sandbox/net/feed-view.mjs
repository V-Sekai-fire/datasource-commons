// The page's view of the STATE feed: each cube's track, when its last sample arrived, and how it is drawn
// (net/blend.mjs). Poses are { posUm, quat } in the wire frame; the page changes basis only to render.

import { DrawnCube, FreezeMeter } from "./blend.mjs";
import { SandboxState } from "./reconcile.mjs";
import { SampleClock } from "./sample-clock.mjs";

export class FeedView {
	constructor({ tickMs, deltaFailTicks }) {
		this.feed = new SandboxState();
		this.sampleClock = new SampleClock();
		this.meter = new FreezeMeter();
		this.drawnCubes = new Map();
		this.tickMs = tickMs;
		this.deltaFailTicks = deltaFailTicks;
	}

	drawnCube(zone, gid) {
		const key = SandboxState.key(zone, gid);
		let drawnCube = this.drawnCubes.get(key);
		if (!drawnCube) {
			drawnCube = new DrawnCube();
			this.drawnCubes.set(key, drawnCube);
		}
		return drawnCube;
	}

	/** The pose the cube's last sample predicts for `nowMs`, or undefined before its first sample. */
	predicted(zone, gid, nowMs) {
		const track = this.feed.get(zone, gid);
		if (!track?.seen) return undefined;
		const { posUm, quat } = track.predict(this.sampleClock.lagTicks(zone, gid, nowMs, this.tickMs));
		return { posUm, quat };
	}

	// Takes a STATE sample; false when it is stale. Unless the page draws the cube itself, the correction it
	// makes starts to fade, measured against the pose the previous sample predicts for the same instant.
	receive(packet, nowMs, drawnByPage = false) {
		const { subIndex: zone, gid } = packet;
		const drawnCube = this.drawnCube(zone, gid);
		const track = this.feed.get(zone, gid);
		const before = !drawnByPage && drawnCube.lastDrawn
			? { pose: this.predicted(zone, gid, nowMs), speedUmPerTick: track.velocityUmPerTick(), epoch: track.epoch } : null;
		if (!this.feed.ingest(packet, nowMs)) return false;
		this.sampleClock.record(zone, gid, nowMs);
		if (before) {
			drawnCube.correct(before.pose, this.predicted(zone, gid, nowMs), nowMs, {
				zone, meter: this.meter, deltaTicks: this.deltaFailTicks, speedUmPerTick: before.speedUmPerTick,
				restarted: this.feed.get(zone, gid).epoch !== before.epoch,
			});
		}
		return true;
	}

	/** Where to draw the cube at `nowMs`, or undefined before its first sample. */
	draw(zone, gid, nowMs) {
		const target = this.predicted(zone, gid, nowMs);
		return target && this.drawnCube(zone, gid).draw(target, nowMs);
	}

	handOver(zone, gid, pose) { this.drawnCube(zone, gid).handOver(pose); }

	// The session came back: every cube fades from where the frozen scene drew it, uncounted.
	handOverAll() { for (const drawnCube of this.drawnCubes.values()) drawnCube.handOver(); }

	forgetTicks(zone) { this.feed.forgetTicks(zone); }
}
