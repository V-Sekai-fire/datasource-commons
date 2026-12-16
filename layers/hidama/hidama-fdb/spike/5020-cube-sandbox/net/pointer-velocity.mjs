// The velocity of a cube dragged with the pointer, lightly smoothed over pointer moves. A pointer sends
// moves only while it moves, so one that sends none for POINTER_STILL_MS has stopped: its velocity is zero,
// not the last move's. The page pushes this velocity, and the authority throws a released cube with it.

// About three ticks. A moving pointer sends a move every frame.
export const POINTER_STILL_MS = 50;
// Half of the way to each move's velocity is closed in one 60 Hz frame, whatever the frame rate.
const SMOOTHING_HALF_LIFE_MS = 1000 / 60;
const AT_REST = [0, 0, 0];

export class PointerVelocity {
	// The grab: the cube's position (metres, per axis) at rest.
	constructor(position, nowMs) {
		this.position = [...position];
		this.movedAtMs = nowMs;
		this.smoothed = AT_REST;
	}

	// A pointer move put the cube at `position`.
	move(position, nowMs) {
		const milliseconds = Math.max(1, nowMs - this.movedAtMs);
		const weight = 1 - 2 ** (-milliseconds / SMOOTHING_HALF_LIFE_MS);
		this.smoothed = this.smoothed.map((value, axis) =>
			value + (((position[axis] - this.position[axis]) * 1000) / milliseconds - value) * weight);
		this.position = [...position];
		this.movedAtMs = nowMs;
	}

	// The velocity in metres per second, per axis.
	at(nowMs) { return nowMs - this.movedAtMs > POINTER_STILL_MS ? AT_REST : this.smoothed; }
}
