// Gates for the space view: the page draws every island its session receives, so a request or reply
// for a cube names that cube's island.
// Run: node net/space-view.mjs

import assert from "node:assert/strict";
import { suite } from "./check.mjs";
import { Op, Outcome, decodeReply } from "./entity-packet.mjs";

const { test, run } = suite("space view");

function clientWithWriter(NetphysClient, handlers = {}) {
	const client = new NetphysClient({ url: "https://127.0.0.1:7443/zone", discoveryUrl: "", certHashB64Url: "", zone: 7777, route: false }, handlers);
	const sent = [];
	client.writer = { write: async (bytes) => { sent.push(bytes); } };
	return { client, sent };
}
const zoneOf = (request) => new DataView(request.buffer, request.byteOffset).getUint32(1, false);

test("a request names its cube's island, not the configured zone", async () => {
	const { NetphysClient } = await import("./transport.mjs");
	const { client, sent } = clientWithWriter(NetphysClient);
	assert.ok(await client.send(Op.GRAB, 5, 101, 7779));
	assert.equal(zoneOf(sent[0]), 7779);
	assert.ok(await client.send(Op.RELEASE, 5, 101));
	assert.equal(zoneOf(sent[1]), 7777, "a request with no island lost the configured zone");
});

test("a reply names the island of the request it answers", async () => {
	const { NetphysClient } = await import("./transport.mjs");
	const replies = [];
	const { client } = clientWithWriter(NetphysClient, { onReply: (reply) => replies.push(reply) });
	await client.send(Op.GRAB, 5, 101, 7779);
	await client.send(Op.GRAB, 5, 101, 7780);
	client.routeHandlers.onReply(decodeReply(new Uint8Array([Outcome.COMMITTED, 0, 0, 0, 5])));
	client.routeHandlers.onReply(decodeReply(new Uint8Array([Outcome.DENIED, 0, 0, 0, 5])));
	assert.deepEqual(replies.map((reply) => [reply.outcome, reply.gid, reply.zone]),
		[[Outcome.COMMITTED, 5, 7779], [Outcome.DENIED, 5, 7780]]);
});

test("a request never answered ages out, so the next reply for that gid names the right island", async () => {
	const { NetphysClient, REPLY_TIMEOUT_MS } = await import("./transport.mjs");
	const replies = [];
	const { client } = clientWithWriter(NetphysClient, { onReply: (reply) => replies.push(reply) });
	let nowMs = 1000;
	client.now = () => nowMs;
	await client.send(Op.RELEASE, 5, 101, 7779); // lost: no reply comes
	nowMs += REPLY_TIMEOUT_MS + 1;
	await client.send(Op.GRAB, 5, 101, 7780);
	client.routeHandlers.onReply(decodeReply(new Uint8Array([Outcome.COMMITTED, 0, 0, 0, 5])));
	client.routeHandlers.onReply(decodeReply(new Uint8Array([Outcome.DENIED, 0, 0, 0, 5]))); // answers nothing open
	assert.deepEqual(replies.map((reply) => reply.zone), [7780, undefined]);
});

test("a dropped session forgets its open requests", async () => {
	const { NetphysClient } = await import("./transport.mjs");
	const replies = [];
	const { client } = clientWithWriter(NetphysClient, { onReply: (reply) => replies.push(reply) });
	client.closed = true; // no reconnect timer in a unit test
	await client.send(Op.GRAB, 5, 101, 7779);
	client.onDrop();
	client.writer = { write: async () => {} };
	await client.send(Op.GRAB, 5, 101, 7780);
	client.routeHandlers.onReply(decodeReply(new Uint8Array([Outcome.COMMITTED, 0, 0, 0, 5])));
	assert.deepEqual(replies.map((reply) => reply.zone), [7780]);
});

await run();
