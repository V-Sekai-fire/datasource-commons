// Gates for keeping the browser's send queue short (bufferbloat): a held cube's pose goes up at most once
// per frame and once per tick, newest pose only, and a datagram the browser could not send in time is
// dropped instead of delaying everything behind it.
// Run: node net/send-queue-gate.mjs

import assert from "node:assert/strict";
import { suite } from "./check.mjs";

const { test, run } = suite("send queue gate");

const TICK_SECONDS = 1 / 64;

// How many frames of `frameSeconds` send poses, out of `frameCount`, through the page's pacer.
async function sendingFrames(frameSeconds, frameCount) {
	const { PosePacer } = await import("./pose-pacer.mjs");
	const pacer = new PosePacer(TICK_SECONDS);
	let sending = 0;
	for (let frame = 0; frame < frameCount; frame++) if (pacer.due(frameSeconds)) sending++;
	return sending;
}

test("a slow frame sends each held cube's newest pose once, not once for every tick it spans", async () => {
	assert.equal(await sendingFrames(0.1, 10), 10, "10 fps, as a busy headless page renders, must send 10 poses a second");
});

test("fast frames send at most one pose per tick", async () => {
	const sending = await sendingFrames(1 / 120, 120);
	assert.ok(sending >= 56 && sending <= 64, `${sending} poses in one second at 120 fps`);
});

test("the first frame after a long stall sends one pose, and owes none after it", async () => {
	const { PosePacer } = await import("./pose-pacer.mjs");
	const pacer = new PosePacer(TICK_SECONDS);
	assert.equal(pacer.due(2), true);
	assert.equal(pacer.due(0), false, "the stall left poses owed, which would come out as a burst");
});

// A WebTransport stand-in that is ready at once and hands over `datagrams`.
function fakeWebTransport(datagrams) {
	return class {
		constructor() {
			this.ready = Promise.resolve();
			this.closed = new Promise(() => {});
			this.datagrams = datagrams;
		}
		close() {}
	};
}

async function connectWith(datagrams) {
	const { NetphysClient } = await import("./transport.mjs");
	globalThis.WebTransport = fakeWebTransport(datagrams);
	try {
		const client = new NetphysClient({ url: "https://127.0.0.1:7443/zone", discoveryUrl: "", certHashB64Url: "AAAA", zone: 7777, route: false });
		assert.equal(await client.connect(), true, "the session did not come up");
	} finally {
		delete globalThis.WebTransport;
	}
}

const datagramsOf = (extra = {}) => ({ readable: new ReadableStream(), writable: new WritableStream(), ...extra });

test("the session drops a datagram the browser could not send within DATAGRAM_MAX_AGE_MS", async () => {
	const { DATAGRAM_MAX_AGE_MS } = await import("./transport.mjs");
	assert.ok(DATAGRAM_MAX_AGE_MS > 0 && DATAGRAM_MAX_AGE_MS <= 100, "a pose older than a few ticks is worth nothing");
	const datagrams = datagramsOf({ outgoingMaxAge: null });
	await connectWith(datagrams);
	assert.equal(datagrams.outgoingMaxAge, DATAGRAM_MAX_AGE_MS);
});

test("a browser without outgoingMaxAge connects as before", async () => {
	const datagrams = datagramsOf();
	await connectWith(datagrams);
	assert.equal("outgoingMaxAge" in datagrams, false);
});

test("a browser that refuses the outgoingMaxAge it lists still connects", async () => {
	const datagrams = datagramsOf();
	Object.defineProperty(datagrams, "outgoingMaxAge", {
		get: () => null,
		set: () => { throw new DOMException("not supported", "NotSupportedError"); },
	});
	await connectWith(datagrams);
});

await run();
