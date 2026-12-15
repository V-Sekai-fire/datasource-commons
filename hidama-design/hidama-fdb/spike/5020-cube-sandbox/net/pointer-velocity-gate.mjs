// Gates for the velocity of a cube dragged with the pointer. The authority throws a released cube with the
// velocity the page pushed last, so a pointer that has stopped must read zero, not its last move's velocity.
// Run: node net/pointer-velocity-gate.mjs

import assert from "node:assert/strict";
import { suite } from "./check.mjs";

const { test, run } = suite("pointer velocity gate");

const FRAME_MS = 1000 / 60;
const close = (actual, expected, tolerance, label) =>
	assert.ok(actual.every((value, axis) => Math.abs(value - expected[axis]) <= tolerance), `${label}: [${actual.join(", ")}]`);

// Drags from `start` at `velocity` (metres per second) for `moves` pointer moves a frame apart.
function drag(pointer, start, velocity, startMs, moves) {
	let nowMs = startMs;
	for (let move = 1; move <= moves; move++) {
		nowMs = startMs + move * FRAME_MS;
		pointer.move(start.map((value, axis) => value + (velocity[axis] * (nowMs - startMs)) / 1000), nowMs);
	}
	return nowMs;
}

test("a steady drag reads its velocity", async () => {
	const { PointerVelocity } = await import("./pointer-velocity.mjs");
	const pointer = new PointerVelocity([0, 1.2, 0], 0);
	const lastMoveMs = drag(pointer, [0, 1.2, 0], [0.5, 0, -0.25], 0, 20);
	close(pointer.at(lastMoveMs), [0.5, 0, -0.25], 0.001, "after 20 moves");
	close(pointer.at(lastMoveMs + FRAME_MS), [0.5, 0, -0.25], 0.001, "a frame with no move is not a stop");
});

test("a pointer that sends no move for POINTER_STILL_MS reads zero", async () => {
	const { PointerVelocity, POINTER_STILL_MS } = await import("./pointer-velocity.mjs");
	const pointer = new PointerVelocity([0, 1.2, 0], 0);
	const lastMoveMs = drag(pointer, [0, 1.2, 0], [0.28, 0, -0.08], 0, 30);
	assert.deepEqual(pointer.at(lastMoveMs + POINTER_STILL_MS + 1), [0, 0, 0], "the hand stopped, so a release must not throw");
	assert.ok(POINTER_STILL_MS <= 64, `${POINTER_STILL_MS} ms is longer than four ticks`);
});

test("a drag that starts again after a stop starts from rest", async () => {
	const { PointerVelocity, POINTER_STILL_MS } = await import("./pointer-velocity.mjs");
	const pointer = new PointerVelocity([0, 1.2, 0], 0);
	const stoppedMs = drag(pointer, [0, 1.2, 0], [1, 0, 0], 0, 30);
	const position = [(1 * stoppedMs) / 1000, 1.2, 0];
	const againMs = stoppedMs + POINTER_STILL_MS * 4;
	pointer.move([position[0] - 0.002, 1.2, 0], againMs);
	assert.ok(pointer.at(againMs)[0] <= 0, `x velocity ${pointer.at(againMs)[0]} still carries the drag before the stop`);
});

test("a page that draws slowly still reads a drag's whole velocity", async () => {
	const { PointerVelocity } = await import("./pointer-velocity.mjs");
	const pointer = new PointerVelocity([0, 1.2, 0], 0);
	let nowMs = 0;
	for (let move = 1; move <= 4; move++) {
		nowMs = move * 100; // one pointer move a frame at 10 frames a second
		pointer.move([(0.5 * nowMs) / 1000, 1.2, 0], nowMs);
	}
	close(pointer.at(nowMs), [0.5, 0, 0], 0.01, "moves 100 ms apart");
});

test("the cube's own grab is the first sample, at rest", async () => {
	const { PointerVelocity } = await import("./pointer-velocity.mjs");
	const pointer = new PointerVelocity([0.3, 1.2, -0.3], 100);
	assert.deepEqual(pointer.at(100), [0, 0, 0]);
	pointer.move([0.3 + 0.5 / 60, 1.2, -0.3], 100 + FRAME_MS);
	close(pointer.at(100 + FRAME_MS), [0.25, 0, 0], 0.001, "one move from rest is smoothed halfway");
});

await run();
