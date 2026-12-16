// Gates for releasing every hold: netphysd keeps a hold until a RELEASE commits, so the page must send
// RELEASE whenever it lets go of a cube, even when a reply, a RELEASE or the session is lost.
// Run: node net/hold-gate.mjs

import assert from "node:assert/strict";
import { suite } from "./check.mjs";
import { Op, Outcome, decodeReply } from "./entity-packet.mjs";
import { ManualTimers } from "./manual-timers.mjs";

const { test, run } = suite("hold gate");

const PLAYER = 101;
const OTHER_PLAYER = 202;

async function holdsUnderTest() {
	const { Holds, RELEASE_RETRIES, RELEASE_RETRY_MS } = await import("./holds.mjs");
	const { REPLY_TIMEOUT_MS } = await import("./transport.mjs");
	const timers = new ManualTimers();
	const sent = [];
	const lost = [];
	const holds = new Holds({
		send: (action, zone, gid) => sent.push([action, zone, gid]),
		onGrabLost: (zone, gid) => lost.push([zone, gid]),
		timers,
		now: () => timers.now(),
	});
	holds.sessionUp();
	const reply = (action, zone, gid, outcome) => holds.onReply({ outcome, gid, zone, action });
	const releases = () => sent.filter(([action]) => action === Op.RELEASE);
	return { holds, timers, sent, lost, reply, releases, RELEASE_RETRIES, RELEASE_RETRY_MS, REPLY_TIMEOUT_MS };
}

test("a GRAB with no reply in REPLY_TIMEOUT_MS lets the cube go and sends RELEASE", async () => {
	const { holds, timers, lost, releases, REPLY_TIMEOUT_MS } = await holdsUnderTest();
	holds.grab(7778, 5);
	timers.advance(REPLY_TIMEOUT_MS - 1);
	assert.deepEqual(lost, [], "the grab was given up before its reply was due");
	timers.advance(1);
	assert.deepEqual(lost, [[7778, 5]]);
	assert.deepEqual(releases(), [[Op.RELEASE, 7778, 5]], "the grab may have committed, so the page must release it");
});

test("a GRAB answered COMMITTED after the page gave up on it is released", async () => {
	const { holds, timers, reply, releases, REPLY_TIMEOUT_MS } = await holdsUnderTest();
	holds.grab(7778, 5);
	timers.advance(REPLY_TIMEOUT_MS);
	reply(Op.RELEASE, 7778, 5, Outcome.DENIED); // the first RELEASE overtook the slow GRAB
	assert.equal(releases().length, 1);
	holds.onReply({ outcome: Outcome.COMMITTED, gid: 5, zone: undefined, action: undefined }); // the late GRAB reply
	assert.deepEqual(releases().at(-1), [Op.RELEASE, 7778, 5]);
	assert.equal(releases().length, 2, "a late COMMITTED must be released again");
});

test("RELEASE is sent again until a reply comes, at most RELEASE_RETRIES more times", async () => {
	const { holds, timers, reply, releases, RELEASE_RETRIES, RELEASE_RETRY_MS } = await holdsUnderTest();
	assert.equal(RELEASE_RETRIES, 3);
	holds.grab(7777, 9);
	reply(Op.GRAB, 7777, 9, Outcome.COMMITTED);
	holds.release(7777, 9);
	assert.equal(releases().length, 1);
	timers.advance(RELEASE_RETRY_MS * 10);
	assert.equal(releases().length, 1 + RELEASE_RETRIES, "a lost RELEASE was not sent again, or was sent without end");
});

test("a reply to RELEASE stops the retries, and a CONFLICT does not", async () => {
	const { holds, timers, reply, releases, RELEASE_RETRY_MS } = await holdsUnderTest();
	holds.grab(7777, 9);
	reply(Op.GRAB, 7777, 9, Outcome.COMMITTED);
	holds.release(7777, 9);
	reply(Op.RELEASE, 7777, 9, Outcome.CONFLICT);
	timers.advance(RELEASE_RETRY_MS);
	assert.equal(releases().length >= 2, true, "a CONFLICT left the hold in place, so RELEASE must go again");
	const sentBeforeAnswer = releases().length;
	reply(Op.RELEASE, 7777, 9, Outcome.COMMITTED);
	timers.advance(RELEASE_RETRY_MS * 10);
	assert.equal(releases().length, sentBeforeAnswer);
});

test("a new grab of the cube stops the old RELEASE retries", async () => {
	const { holds, timers, reply, releases, RELEASE_RETRY_MS } = await holdsUnderTest();
	holds.grab(7777, 9);
	reply(Op.GRAB, 7777, 9, Outcome.COMMITTED);
	holds.release(7777, 9);
	holds.grab(7777, 9);
	reply(Op.RELEASE, 7777, 9, Outcome.COMMITTED); // the authority answers in order: the old RELEASE, then the new GRAB
	reply(Op.GRAB, 7777, 9, Outcome.COMMITTED);
	timers.advance(RELEASE_RETRY_MS * 10);
	assert.equal(releases().length, 1, "a stale RELEASE retry would drop the new hold");
});

test("a DENIED grab lets the cube go and sends one RELEASE, as the reply may not be the grab's", async () => {
	const { holds, timers, lost, reply, releases, REPLY_TIMEOUT_MS } = await holdsUnderTest();
	holds.grab(7777, 3);
	reply(Op.GRAB, 7777, 3, Outcome.DENIED);
	assert.deepEqual(lost, [[7777, 3]]);
	reply(Op.RELEASE, 7777, 3, Outcome.DENIED);
	timers.advance(REPLY_TIMEOUT_MS * 2);
	assert.deepEqual(releases(), [[Op.RELEASE, 7777, 3]]);
});

test("every cube held when the session dropped is released once the session is back", async () => {
	const { holds, timers, reply, releases } = await holdsUnderTest();
	holds.grab(7777, 1);
	reply(Op.GRAB, 7777, 1, Outcome.COMMITTED);
	holds.grab(7778, 2); // its reply never came
	holds.sessionLost();
	holds.release(7777, 1); // the page let go while the session was down
	timers.advance(10000);
	assert.deepEqual(releases(), [], "nothing can be sent while the session is down");
	holds.sessionUp();
	assert.deepEqual(releases().map(([, zone, gid]) => [zone, gid]).sort(), [[7777, 1], [7778, 2]]);
});

test("pagehide releases every cube the page holds or is grabbing", async () => {
	const { holds, reply, releases } = await holdsUnderTest();
	holds.grab(7777, 1);
	reply(Op.GRAB, 7777, 1, Outcome.COMMITTED);
	holds.grab(7778, 2);
	holds.releaseAll();
	assert.deepEqual(releases().map(([, zone, gid]) => [zone, gid]).sort(), [[7777, 1], [7778, 2]]);
});

test("a reply names the request it answers", async () => {
	const { NetphysClient } = await import("./transport.mjs");
	const replies = [];
	const client = new NetphysClient({ url: "https://127.0.0.1:7443/zone", discoveryUrl: "", certHashB64Url: "", zone: 7777, route: false },
		{ onReply: (answer) => replies.push(answer) });
	client.writer = { write: async () => {} };
	await client.send(Op.GRAB, 5, PLAYER, 7778);
	await client.send(Op.RELEASE, 5, PLAYER, 7778);
	client.routeHandlers.onReply(decodeReply(new Uint8Array([Outcome.COMMITTED, 0, 0, 0, 5])));
	client.routeHandlers.onReply(decodeReply(new Uint8Array([Outcome.COMMITTED, 0, 0, 0, 5])));
	assert.deepEqual(replies.map((answer) => [answer.action, answer.zone]), [[Op.GRAB, 7778], [Op.RELEASE, 7778]]);
});

// netphysd's rebacApply for GRAB and RELEASE (NetphysCore.h): a GRAB is DENIED while another player holds
// the cube, and a RELEASE is DENIED unless this player holds it.
class AuthorityModel {
	constructor() { this.holders = new Map(); }
	holderOf(zone, gid) { return this.holders.get(`${zone}:${gid}`); }
	apply(action, zone, gid, player) {
		const cubeKey = `${zone}:${gid}`;
		const holder = this.holders.get(cubeKey);
		switch (action) {
			case Op.GRAB:
				if (holder !== undefined && holder !== player) return Outcome.DENIED;
				this.holders.set(cubeKey, player);
				return Outcome.COMMITTED;
			case Op.RELEASE:
				if (holder !== player) return Outcome.DENIED;
				this.holders.delete(cubeKey);
				return Outcome.COMMITTED;
			default:
				return Outcome.ERR;
		}
	}
	// One 13-byte request in, its 5-byte reply out.
	answer(request) {
		const view = new DataView(request.buffer, request.byteOffset, request.byteLength);
		const gid = view.getUint32(5, false);
		const reply = new Uint8Array(5);
		reply[0] = this.apply(view.getUint8(0), view.getUint32(1, false), gid, view.getUint32(9, false));
		new DataView(reply.buffer).setUint32(1, gid, false);
		return reply;
	}
}

// The page's own transport and Holds, wired as index.html wires them, in front of the authority model.
// Each request waits on the wire until the test serves it; the authority answers in the order it arrives.
async function pageAndAuthority() {
	const { Holds, RELEASE_RETRIES, RELEASE_RETRY_MS } = await import("./holds.mjs");
	const { NetphysClient, REPLY_TIMEOUT_MS, routeDatagram } = await import("./transport.mjs");
	const timers = new ManualTimers();
	const authority = new AuthorityModel();
	const wire = [];
	const written = [];
	const inHand = new Set(); // what the page shows in the hand, as index.html's `mine`
	const lost = [];
	const client = new NetphysClient({ url: "https://127.0.0.1:7443/zone", discoveryUrl: "", certHashB64Url: "", zone: 7777, route: false },
		{ onReply: (answer) => holds.onReply(answer) });
	client.now = () => timers.now();
	client.writer = { write: async (request) => { wire.push(request); written.push(request[0]); } };
	const holds = new Holds({
		send: (action, zone, gid) => client.send(action, gid, PLAYER, zone),
		onGrabLost: (zone, gid) => { lost.push([zone, gid]); inHand.delete(`${zone}:${gid}`); },
		timers,
		now: () => timers.now(),
	});
	holds.sessionUp();
	const page = {
		grab: (zone, gid) => { inHand.add(`${zone}:${gid}`); return holds.grab(zone, gid); },
		release: (zone, gid) => { inHand.delete(`${zone}:${gid}`); holds.release(zone, gid); },
	};
	const deliver = (reply) => routeDatagram(reply, client.routeHandlers);
	// Serve the oldest request on the wire. `request: "lost"` drops it on the way to the authority,
	// `reply: "lost"` drops its answer on the way back, and `reply: "held"` returns the answer to deliver later.
	const serve = ({ request = "delivered", reply = "delivered" } = {}) => {
		const sent = wire.shift();
		assert.ok(sent, "no request is waiting on the wire");
		if (request === "lost") return undefined;
		const answer = authority.answer(sent);
		switch (reply) {
			case "delivered": deliver(answer); return undefined;
			case "held": return answer;
			default: return undefined;
		}
	};
	// Answer every request and let every timer run, until the page sends nothing more.
	const settle = () => {
		for (let round = 0; round < 100; round++) {
			while (wire.length) serve();
			if (!timers.pending.size) return;
			timers.advance(RELEASE_RETRY_MS);
		}
		assert.fail("the page never stopped sending");
	};
	// Once settled, the authority holds a cube for this page exactly when the page shows it in the hand.
	const assertAgreement = (zone, gid) => {
		const shown = inHand.has(`${zone}:${gid}`);
		assert.equal(authority.holderOf(zone, gid) === PLAYER, shown,
			shown ? "the page shows a cube in the hand that the authority did not give it" : "the authority holds a cube the page let go of");
	};
	const releasesWritten = () => written.filter((action) => action === Op.RELEASE).length;
	return { page, authority, timers, wire, lost, serve, deliver, settle, assertAgreement, releasesWritten,
		RELEASE_RETRIES, RELEASE_RETRY_MS, REPLY_TIMEOUT_MS };
}

for (const [whatWasLost, firstRelease] of [["the RELEASE", { request: "lost" }], ["the RELEASE's reply", { reply: "lost" }]]) {
	test(`a quick re-grab after ${whatWasLost} was lost keeps the cube in the hand`, async () => {
		const { page, timers, lost, serve, settle, assertAgreement, RELEASE_RETRY_MS } = await pageAndAuthority();
		page.grab(7777, 9);
		serve();
		page.release(7777, 9);
		serve(firstRelease);
		timers.advance(RELEASE_RETRY_MS);
		serve(); // the retry: COMMITTED, or DENIED when the first RELEASE already let go
		page.grab(7777, 9); // the retry's open request has not aged out, so the GRAB's reply pairs with it
		serve();
		settle();
		assert.deepEqual(lost, [], "the page dropped a cube the authority gave it");
		assertAgreement(7777, 9);
	});
}

test("a GRAB answered just after the page gave up on it ends with the cube released", async () => {
	const { page, timers, lost, serve, deliver, settle, assertAgreement, releasesWritten, RELEASE_RETRIES, REPLY_TIMEOUT_MS } = await pageAndAuthority();
	page.grab(7778, 5);
	const slowAnswer = serve({ reply: "held" });
	timers.advance(REPLY_TIMEOUT_MS);
	assert.deepEqual(lost, [[7778, 5]]);
	timers.advance(1);
	deliver(slowAnswer);
	settle();
	assertAgreement(7778, 5);
	assert.ok(releasesWritten() <= 1 + RELEASE_RETRIES, `${releasesWritten()} RELEASEs for one grab`);
});

test("a re-grab the authority denies after an old RELEASE committed lets the cube go", async () => {
	const { page, authority, lost, serve, settle, assertAgreement } = await pageAndAuthority();
	page.grab(7777, 9);
	serve();
	page.release(7777, 9);
	page.grab(7777, 9);
	serve(); // the RELEASE commits, and its COMMITTED comes first
	authority.apply(Op.GRAB, 7777, 9, OTHER_PLAYER); // another player takes the cube in between
	serve(); // the re-grab: DENIED
	settle();
	assert.deepEqual(lost, [[7777, 9]]);
	assertAgreement(7777, 9);
});

test("replies held up longer than REPLY_TIMEOUT_MS leave the authority holding nothing the page let go of", async () => {
	const { page, timers, wire, serve, deliver, settle, assertAgreement, RELEASE_RETRY_MS, REPLY_TIMEOUT_MS } = await pageAndAuthority();
	page.grab(7777, 9);
	serve();
	page.release(7777, 9);
	timers.advance(REPLY_TIMEOUT_MS + RELEASE_RETRY_MS); // the authority stalls; the page gives up on every RELEASE
	page.grab(7777, 9);
	const heldUp = [];
	while (wire.length) heldUp.push(serve({ reply: "held" })); // the authority catches up, and its answers come together
	heldUp.forEach(deliver);
	settle();
	assertAgreement(7777, 9);
});

// What a grab told its caller by now, or "UNDECIDED": awaiting a decision that never comes would end the run
// silently, with no test failed.
const decisionNow = (decision) => Promise.race([decision, Promise.resolve("UNDECIDED")]);

test("a re-grab confirmed by a COMMITTED paired with a stale RELEASE tells its caller COMMITTED", async () => {
	const { page, timers, serve, settle, RELEASE_RETRY_MS } = await pageAndAuthority();
	page.grab(7777, 9);
	serve();
	page.release(7777, 9);
	serve({ request: "lost" });
	timers.advance(RELEASE_RETRY_MS);
	serve();
	const decision = page.grab(7777, 9);
	serve(); // its COMMITTED pairs with the retry's open RELEASE
	settle();
	assert.equal(await decisionNow(decision), "COMMITTED", "the WebMCP grab would report a failure while the page holds the cube");
});

test("a grab the page lets go of tells its caller why: the outcome, or NO_REPLY", async () => {
	const { holds, timers, reply, REPLY_TIMEOUT_MS } = await holdsUnderTest();
	const denied = holds.grab(7777, 3);
	reply(Op.GRAB, 7777, 3, Outcome.DENIED);
	const unanswered = holds.grab(7778, 5);
	timers.advance(REPLY_TIMEOUT_MS);
	assert.deepEqual([await decisionNow(denied), await decisionNow(unanswered)], ["DENIED", "NO_REPLY"]);
});

test("a grab still waiting when the session drops tells its caller NO_REPLY", async () => {
	const { holds } = await holdsUnderTest();
	const decision = holds.grab(7777, 1);
	holds.sessionLost();
	assert.equal(await decisionNow(decision), "NO_REPLY");
});

await run();
