// Gates for telling the authority's datagrams apart. A datagram has no tag byte: a 100-byte EntityPacket
// names its class, and a command its type, and a 5-byte datagram is a reply. Command type 1 is the
// heartbeat a node sends for each island it hosts. Nothing else reaches a handler, so no datagram the
// page does not read can become a cube or a fake reply.
// Run: node net/datagram-gate.mjs

import assert from "node:assert/strict";
import { suite } from "./check.mjs";
import { Class, Outcome, encode } from "./entity-packet.mjs";

const { test, run } = suite("datagram gate");

const ZONE = 7777;
const PLAYER = 101;
const NODE = 3;
const HEARTBEAT_TYPE = 1;
const HEARTBEAT_USED_BYTES = 36;

const packet = ({ gid = 4, classOwner = (Class.prop << 24) | PLAYER, subIndex = ZONE } = {}) => encode({
	gid, posUm: [0n, 300000n, 0n], vel: [0, 0, 0], accel: [0, 0, 0], hlc: 640n, classOwner, subIndex, rot: [0, 0, 0],
});
const command = ({ gid = 0, type = HEARTBEAT_TYPE } = {}) =>
	packet({ gid, classOwner: (Class.command << 24) | NODE, subIndex: (HEARTBEAT_USED_BYTES << 16) | type });
const reply = () => new Uint8Array([Outcome.COMMITTED, 0, 0, 0, 5]);

async function routed(datagrams) {
	const { routeDatagram } = await import("./transport.mjs");
	const calls = [];
	const handlers = {
		onState: (state) => calls.push(["state", state.gid]),
		onReply: (answer) => calls.push(["reply", answer.outcome]),
		onHeartbeat: () => calls.push(["heartbeat"]),
	};
	for (const bytes of datagrams) routeDatagram(bytes, handlers);
	return calls;
}

test("a heartbeat goes to the heartbeat handler and never becomes a cube, whatever its gid", async () => {
	assert.deepEqual(await routed([command(), command({ gid: 5 })]), [["heartbeat"], ["heartbeat"]]);
});

test("a command of another type, or a packet whose class byte is unlisted, reaches no handler", async () => {
	const otherCommand = command({ gid: 5, type: 2 });
	const unlistedClass = packet({ classOwner: (9 << 24) | PLAYER });
	assert.deepEqual(await routed([otherCommand, unlistedClass]), []);
});

test("a prop packet is STATE and a 5-byte datagram is a reply", async () => {
	assert.deepEqual(await routed([packet({ gid: 4 }), reply()]), [["state", 4], ["reply", Outcome.COMMITTED]]);
});

test("a datagram of any other size reaches no handler", async () => {
	const sizes = [0, 4, 6, 12, 13, 99, 101, 200];
	const datagrams = sizes.map((size) => {
		const bytes = new Uint8Array(size);
		bytes.set(packet().subarray(0, Math.min(size, 100)));
		if (size === 200) bytes.set(packet(), 100); // two packets back to back
		return bytes;
	});
	assert.deepEqual(await routed(datagrams), []);
});

await run();
