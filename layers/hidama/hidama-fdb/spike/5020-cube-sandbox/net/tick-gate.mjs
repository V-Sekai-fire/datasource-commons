// Gates for the tick in a prop's payload (bytes 68-75), read and written with net/entity_prop_payload.mjs,
// copied unchanged from contract-entity-packet with its golden rows. On a STATE frame the tick is the
// island tick of the committed pose: the page keeps the newest for each (zone, gid), drops a strictly
// lower one, and forgets them on a reconnect and when an island's epoch goes down. On a push it is the
// page's own tick, from 1. A sender that writes 0 keeps the old behaviour.
// Run: node net/tick-gate.mjs

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { suite } from "./check.mjs";
import { Class, encode } from "./entity-packet.mjs";
import { PAYLOAD_LEN, PAYLOAD_OFFSET, PROP_OFF, readPropPayload, writePropPayload } from "./entity_prop_payload.mjs";
import { routeDatagram } from "./transport.mjs";

const { test, run } = suite("tick gate");

const ZONE = 7777, OTHER_ZONE = 7778, GID = 4, OTHER_GID = 5, PLAYER = 101;
const TICK_MS = 1000 / 64;
const LARGEST_TICK = (1n << 64n) - 1n;

const bytesOf = (hex) => new Uint8Array(Buffer.from(hex, "hex"));
const goldenRows = () => readFileSync(new URL("./prop_payload_golden.csv", import.meta.url), "utf8")
	.trim().split("\n").slice(1).map((row) => {
		const [hex, x, y, z, tick] = row.split(",");
		return { hex, fields: { angVel: [Number(x), Number(y), Number(z)], tick: BigInt(tick) } };
	});
const samePayload = (a, b) => a !== null && a.angVel.every((code, axis) => code === b.angVel[axis]) && a.tick === b.tick;
const rowsMissed = (read) => goldenRows().filter(({ hex, fields }) => !samePayload(read(bytesOf(hex)), fields));

// A cube at rest at `x` µm, as netphysd sends it: a prop of `zone` with its clock, stamped with `tick` if given.
function stateBytes({ x = 0, hlc = 5n, tick, zone = ZONE, gid = GID }) {
	const bytes = encode({
		gid, subIndex: zone, classOwner: Class.prop << 24, hlc, posUm: [BigInt(x), 250000n, 0n],
		vel: [0, 0, 0], accel: [0, 0, 0], rot: [0, 0, 0], payload: new Uint8Array(0),
	});
	return tick === undefined ? bytes : writePropPayload(bytes, { angVel: [0, 0, 0], tick });
}

async function viewOf() {
	const { FeedView } = await import("./feed-view.mjs");
	return new FeedView({ tickMs: TICK_MS, deltaFailTicks: 6 });
}
// What the page does with a datagram: route it by size and class, then hand a STATE frame to the feed.
function receive(view, bytes, nowMs) {
	let taken = null;
	routeDatagram(bytes, { onState: (packet) => { taken = view.receive(packet, nowMs); } });
	return taken;
}
const xOf = (view, zone = ZONE, gid = GID) => view.predicted(zone, gid, 0).posUm[0];
const beat = (zone, owner, epoch) => ({ zone, owner: BigInt(owner), epoch: BigInt(epoch), tick: 0n, durableTick: 0n });

test("the copied codec reads every golden row's angular velocity and tick, and writes them back to the row's bytes", () => {
	assert.equal(goldenRows().length, 64);
	const missed = rowsMissed(readPropPayload);
	assert.equal(missed.length, 0, `${missed.length} rows differ, the first is ${missed[0]?.hex}`);
	const rewritten = goldenRows().filter(({ hex, fields }) => {
		const bytes = bytesOf(hex).fill(0xff, PAYLOAD_OFFSET, PAYLOAD_OFFSET + PAYLOAD_LEN);
		return Buffer.from(writePropPayload(bytes, fields)).toString("hex") !== hex;
	});
	assert.equal(rewritten.length, 0);
});

test("a reader that takes the tick as 32 bits fails the golden rows", () => {
	const tickAs32Bits = (bytes) => ({ ...readPropPayload(bytes), tick: BigInt(new DataView(bytes.buffer).getUint32(PROP_OFF.TICK, true)) });
	assert.ok(rowsMissed(tickAs32Bits).length > 0);
});

test("decode reads a STATE frame's island tick from bytes 68-75, and 0 from a frame that is not stamped or not a prop", async () => {
	const { decode } = await import("./entity-packet.mjs");
	assert.equal(decode(stateBytes({ tick: LARGEST_TICK })).tick, LARGEST_TICK);
	assert.equal(decode(stateBytes({})).tick, 0n);
	const node = stateBytes({ tick: 9n });
	node[51] = Class.node;
	assert.equal(decode(node).tick, 0n);
});

test("through the wire, a frame with a lower tick than the newest taken for its cube is dropped, and an equal tick is taken", async () => {
	const view = await viewOf();
	assert.equal(receive(view, stateBytes({ x: 1000, tick: 10n }), 0), true);
	assert.equal(receive(view, stateBytes({ x: 2000, tick: 9n }), 10), false);
	assert.equal(xOf(view), 1000);
	assert.equal(receive(view, stateBytes({ x: 3000, tick: 10n }), 20), true);
	assert.equal(xOf(view), 3000);
	assert.equal(receive(view, stateBytes({ x: 4000, tick: 11n }), 30), true);
	assert.equal(receive(view, stateBytes({ x: 5000, tick: 10n }), 40), false);
	assert.equal(xOf(view), 4000);
});

test("tick 0 sorts first, and each (zone, gid) keeps its own newest tick", async () => {
	const view = await viewOf();
	assert.equal(receive(view, stateBytes({ x: 1000, tick: 0n }), 0), true);
	assert.equal(receive(view, stateBytes({ x: 2000, tick: 5n }), 10), true);
	assert.equal(receive(view, stateBytes({ x: 3000, tick: 0n }), 20), false);
	assert.equal(receive(view, stateBytes({ x: 7000, tick: 1n, gid: OTHER_GID }), 30), true);
	assert.equal(receive(view, stateBytes({ x: 8000, tick: 2n, zone: OTHER_ZONE }), 40), true);
	assert.deepEqual([xOf(view), xOf(view, ZONE, OTHER_GID), xOf(view, OTHER_ZONE)], [2000, 7000, 8000]);
});

test("frames dropped for a lower tick never count toward the clock's restart run", async () => {
	const view = await viewOf();
	receive(view, stateBytes({ x: 1000, hlc: 9n, tick: 100n }), 0);
	for (let frame = 1; frame <= 40; frame++) receive(view, stateBytes({ x: 0, hlc: 0n, tick: 50n + BigInt(frame) }), frame * TICK_MS);
	const track = view.feed.get(ZONE, GID);
	assert.deepEqual([track.epoch, track.hlc, xOf(view)], [0, 9n, 1000]);
	assert.equal(receive(view, stateBytes({ x: 2000, hlc: 9n, tick: 101n }), 41 * TICK_MS), true);
});

test("an equal or newer tick still answers to the clock: an older clock waits for the 250 ms run, as frames without a tick do", async () => {
	for (const stamped of [true, false]) {
		const view = await viewOf();
		const tickOf = (frame) => (stamped ? 100n + BigInt(frame) : undefined);
		receive(view, stateBytes({ x: 1000, hlc: 9n, tick: tickOf(0) }), 0);
		assert.equal(receive(view, stateBytes({ x: 0, hlc: 8n, tick: tickOf(0) }), 1), false, `stamped ${stamped}`);
		let restartedAtMs = null;
		for (let frame = 1; frame <= 40 && restartedAtMs === null; frame++) {
			if (receive(view, stateBytes({ x: 0, hlc: 0n, tick: tickOf(frame) }), frame * TICK_MS)) restartedAtMs = frame * TICK_MS;
		}
		assert.ok(restartedAtMs >= 250, `stamped ${stamped}: the older clock was taken at ${restartedAtMs} ms`);
		assert.equal(view.feed.get(ZONE, GID).epoch, 1, `stamped ${stamped}`);
	}
});

test("a reconnect forgets every tick, so each island's next frame is taken whatever its tick", async () => {
	const view = await viewOf();
	receive(view, stateBytes({ x: 1000, tick: 100n }), 0);
	receive(view, stateBytes({ x: 1000, tick: 100n, zone: OTHER_ZONE }), 0);
	view.forgetTicks();
	assert.equal(receive(view, stateBytes({ x: 2000, tick: 0n }), 10), true);
	assert.equal(receive(view, stateBytes({ x: 3000, tick: 3n, zone: OTHER_ZONE }), 10), true);
	assert.equal(receive(view, stateBytes({ x: 4000, tick: 2n, zone: OTHER_ZONE }), 20), false);
});

test("a lower epoch taken for an island forgets that island's ticks, and no other heartbeat forgets any", async () => {
	const view = await viewOf();
	const { AuthorityGaps } = await import("./authority-gaps.mjs");
	const forgotten = [];
	const gaps = new AuthorityGaps({ onEpochWentDown: (zone) => { forgotten.push(zone); view.forgetTicks(zone); } });
	gaps.receive(beat(ZONE, 3, 7), 0); // an island's first heartbeat
	gaps.receive(beat(OTHER_ZONE, 3, 7), 0);
	receive(view, stateBytes({ x: 1000, tick: 1000n }), 0);
	receive(view, stateBytes({ x: 1000, tick: 1000n, zone: OTHER_ZONE }), 0);
	gaps.receive(beat(ZONE, 4, 8), 100); // a takeover at a higher epoch continues the tick
	gaps.receive(beat(ZONE, 4, 2), 200); // node 4's own lower epoch: its epochs started again
	assert.deepEqual(forgotten, [ZONE]);
	assert.equal(receive(view, stateBytes({ x: 2000, tick: 5n }), 210), true);
	assert.equal(receive(view, stateBytes({ x: 2000, tick: 5n, zone: OTHER_ZONE }), 210), false);
	for (let atMs = 300; atMs <= 550; atMs += 125) gaps.receive(beat(OTHER_ZONE, 9, 1), atMs); // fenced, until 375 ms of them
	assert.deepEqual(forgotten, [ZONE]);
	gaps.receive(beat(OTHER_ZONE, 9, 1), 675);
	assert.deepEqual(forgotten, [ZONE, OTHER_ZONE]);
	assert.equal(receive(view, stateBytes({ x: 3000, tick: 6n, zone: OTHER_ZONE }), 680), true);
});

test("the limit: after a forget, a late frame from before the restart takes its old tick back, and drops the new frames", async () => {
	const view = await viewOf();
	receive(view, stateBytes({ x: 1000, tick: 1000n }), 0);
	view.forgetTicks(ZONE);
	assert.equal(receive(view, stateBytes({ x: 2000, tick: 5n }), 10), true);
	assert.equal(receive(view, stateBytes({ x: 1000, tick: 990n }), 20), true);
	assert.equal(receive(view, stateBytes({ x: 3000, tick: 6n }), 30), false);
});

test("a push carries the page's tick from 1, 64 a second, and no other byte changes", async () => {
	const { NetphysClient } = await import("./transport.mjs");
	const client = new NetphysClient({ url: "https://127.0.0.1:7443/zone", discoveryUrl: "", certHashB64Url: "", zone: ZONE, route: false });
	const written = [];
	client.writer = { write: async (bytes) => { written.push(bytes); } };
	const pose = [GID, PLAYER, [1n, -2n, 3n], [4, -5, 6], [7, -8, 9], ZONE];
	for (const nowMs of [0, 15.6, TICK_MS, 1000]) await client.sendState(...pose, nowMs);
	client.now = () => 2000;
	await client.sendState(...pose);
	assert.deepEqual(written.map((bytes) => readPropPayload(bytes)?.tick), [1n, 1n, 2n, 65n, 129n]);
	const unstamped = encode({
		gid: GID, posUm: [1n, -2n, 3n], vel: [4, -5, 6], accel: [0, 0, 0], hlc: 0n,
		classOwner: (Class.prop << 24) | PLAYER, subIndex: ZONE, rot: [7, -8, 9], payload: new Uint8Array(0),
	});
	for (const bytes of written) {
		const changed = [...bytes].flatMap((value, index) => (value === unstamped[index] ? [] : [index]));
		assert.ok(changed.every((index) => index >= PROP_OFF.TICK && index < PROP_OFF.RESERVED), `bytes ${changed} changed`);
	}
});

test("the page stamps each push with the time its pose was taken, and wires both forgets", () => {
	const page = readFileSync(new URL("../index.html", import.meta.url), "utf8");
	const pushes = page.match(/client\.sendState\(gid, PLAYER, pose\.posUm, pose\.velCodes, pose\.rotCodes, zone, nowMs\);/g) ?? [];
	assert.equal(pushes.length, 2);
	assert.equal((page.match(/client\.sendState\(/g) ?? []).length, 2);
	assert.match(page, /const nowMs = performance\.now\(\);\s*const pose = heldPoseOf\(box, nowMs\);/);
	assert.match(page, /case Status\.up:(?:(?!break;)[^])*feedView\.forgetTicks\(\);/);
	assert.match(page, /new AuthorityGaps\(\{ onEpochWentDown: \(zone\) => feedView\.forgetTicks\(zone\) \}\)/);
});

await run();
