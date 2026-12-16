// Transport-free, browser-free proof of the S1 multiplayer round-trip. Two clients share cube state
// through an in-process mirror of the fdbserver authority: HidamaWt.cpp:81-108 rebacApply over a tiny
// serializable KV with optimistic concurrency, so a genuine simultaneous grab produces exactly one
// CONFLICT (error_code_not_committed) just as the real guarded commit does. It exercises the real
// client code paths — encodeRequest -> routeDatagram -> reconcile.SandboxState.predict — so when S0
// is built and two Firefox tabs connect, only the WebTransport carrier differs from what runs here.
// Run: node net/loopback.mjs

import assert from "node:assert/strict";
import { Op, Outcome, Class, encode, encodeRequest, decodeReply } from "./entity-packet.mjs";
import { routeDatagram } from "./transport.mjs";
import { SandboxState } from "./reconcile.mjs";

const ZONE = 7777;
let pass = 0;
const ok = (c, m) => { assert.ok(c, m); console.log("  ok:", m); pass++; };

// ── the authority: a serializable KV + rebacApply, ported 1:1 from HidamaWt.cpp ──────────────────
const key = (cls, gid) => `${cls}:${ZONE}:${gid}`;

class Store {
	constructor() { this.kv = new Map(); this.ver = 0; } // kv: key -> { v, ver }
	begin() {
		// Snapshot reads at begin (a fixed read version), so two txns that start together both see the
		// pre-race state and the second to commit conflicts — the serializable guarded-commit behaviour.
		const snap = new Map(this.kv), reads = new Map(), writes = new Map(), self = this;
		return {
			get(k) { const e = snap.get(k); reads.set(k, e ? e.ver : -1); return e ? e.v : undefined; },
			set(k, v) { writes.set(k, v); },
			clear(k) { writes.set(k, undefined); },
			commit() { // optimistic: fail if any read key moved since it was read
				for (const [k, rv] of reads) { const e = self.kv.get(k); if ((e ? e.ver : -1) !== rv) throw new Error("not_committed"); }
				self.ver++;
				for (const [k, v] of writes) { if (v === undefined) self.kv.delete(k); else self.kv.set(k, { v, ver: self.ver }); }
			},
		};
	}
}

// GRAB=grab+controls, TAKE=controls, STATE=write transform (carries pos/vel/rot here), RELEASE=drop.
function rebacApply(tr, gid, player, action, motion) {
	const holder = tr.get(key(9, gid)), owner = tr.get(key(4, gid));
	const clk = tr.get(key(5, gid)) ?? 0;
	const blocked = holder !== undefined && holder !== player;
	try {
		if (action === Op.GRAB || action === Op.TAKE) {
			if (blocked) return Outcome.DENIED;
			if (action === Op.GRAB) tr.set(key(9, gid), player);
			tr.set(key(4, gid), player);
		} else if (action === Op.STATE) {
			if ((owner ?? 0) !== player) return Outcome.DENIED;
			tr.set(key(2, gid), motion); // the stand-in transform, made concrete for the feed
		} else { // RELEASE
			if (!(holder !== undefined && holder === player)) return Outcome.DENIED;
			tr.clear(key(9, gid));
		}
		tr.set(key(5, gid), clk + 1);
		tr.commit();
		return Outcome.COMMITTED;
	} catch (e) { return e.message === "not_committed" ? Outcome.CONFLICT : Outcome.ERR; }
}

// After a committed mutation the server broadcasts the affected cube as an EntityPacket datagram.
function broadcastState(store, gid, sinks) {
	const snap = store.begin();
	const owner = snap.get(key(4, gid)) ?? 0;
	const m = snap.get(key(2, gid)) ?? { posUm: [0n, 0n, 0n], vel: [0, 0, 0], rot: [0, 0, 0] };
	const bytes = encode({
		gid, posUm: m.posUm, vel: m.vel, accel: [0, 0, 0],
		hlc: BigInt(snap.get(key(5, gid)) ?? 0), classOwner: (Class.prop << 24) | (owner & 0xffffff),
		subIndex: ZONE, rot: m.rot, payload: new Uint8Array(0),
	});
	for (const sink of sinks) routeDatagram(bytes, sink);
}

// A client: its reconcile state, plus a request issued through the same encode/decode as the browser.
function makeClient(player) {
	const net = new SandboxState();
	const replies = [];
	const handlers = { onState: (p) => net.ingest(p), onReply: (r) => replies.push(r) };
	return { player, net, replies, handlers };
}
function request(store, client, action, gid, motion, allSinks) {
	const req = encodeRequest(action, ZONE, gid, client.player); // 13-byte wire, exactly as index.html sends
	const reqView = req; // (server would read these bytes off the datagram)
	const tr = store.begin();
	const outcome = rebacApply(tr, (reqView[5] << 24 | reqView[6] << 16 | reqView[7] << 8 | reqView[8]) >>> 0, client.player, action, motion);
	routeDatagram(new Uint8Array([outcome, 0, 0, 0, gid & 0xff]), client.handlers); // 5-byte reply datagram
	if (outcome === Outcome.COMMITTED) broadcastState(store, gid, allSinks);
	return outcome;
}

// ── the scenario ──────────────────────────────────────────────────────────────────────────────────
const store = new Store();
const A = makeClient(0xA1), B = makeClient(0xB2);
const sinks = [A.handlers, B.handlers];

// 1. A grabs cube 5; B learns it from the STATE feed (owner != B).
{
	const out = request(store, A, Op.GRAB, 5, null, sinks);
	ok(out === Outcome.COMMITTED, "A GRAB cube 5 -> COMMITTED");
	ok(decodeReply(new Uint8Array([out, 0, 0, 0, 5])).outcome === Outcome.COMMITTED, "A reply decodes COMMITTED");
	ok(B.net.heldByOther(ZONE, 5, B.player), "B sees cube 5 held by another via the feed");
	ok(!A.net.heldByOther(ZONE, 5, A.player), "A sees cube 5 as its own, not held-by-other");
}

// 2. A throws: a STATE update with a real velocity; B reconciles and predicts the cube forward.
{
	// 0.30 m along +x this tick: posUm x = 300000, vel code chosen so dispUm marches it on.
	const motion = { posUm: [300000n, 600000n, 0n], vel: [12000, 0, 0], rot: [0, 0, 0] };
	const out = request(store, A, Op.STATE, 5, motion, sinks);
	ok(out === Outcome.COMMITTED, "A STATE (throw) cube 5 -> COMMITTED");
	const atAck = B.net.track(ZONE, 5).predict(0).posM;
	ok(Math.abs(atAck[0] - 0.30) < 1e-9 && Math.abs(atAck[1] - 0.60) < 1e-9, "B reconciles the acked position (0.30, 0.60)");
	const ahead = B.net.track(ZONE, 5).predict(4).posM; // 4 ticks of dead reckoning
	ok(ahead[0] > atAck[0], "B's predictor dead-reckons cube 5 forward along +x between feed samples");
}

// 3. concurrent grab of a free cube 9 -> exactly one COMMITTED, one CONFLICT, then resolved.
{
	const trA = store.begin(), trB = store.begin(); // both snapshot cube 9 as free (true race)
	const outA = rebacApply(trA, 9, A.player, Op.GRAB, null);
	const outB = rebacApply(trB, 9, B.player, Op.GRAB, null);
	const outcomes = [outA, outB].sort();
	ok(outcomes[0] === Outcome.COMMITTED && outcomes[1] === Outcome.CONFLICT,
		`concurrent GRAB cube 9 -> one COMMITTED one CONFLICT (got ${outA}, ${outB})`);
	broadcastState(store, 9, sinks); // winner's state goes out
	const winner = store.begin().get(key(4, 9));
	const loser = outA === Outcome.COMMITTED ? B : A;
	ok(loser.net.heldByOther(ZONE, 9, loser.player), "the loser resolves: sees cube 9 held by the winner");
	// the loser retries and is cleanly denied (no second owner) — contention stays fork-free
	const retry = request(store, loser, Op.GRAB, 9, null, sinks);
	ok(retry === Outcome.DENIED, "the loser's retry on cube 9 -> DENIED (single owner holds)");
	ok(store.begin().get(key(4, 9)) === winner, "cube 9 still has exactly the one winning owner");
}

console.log(`\nALL ${pass} CHECKS PASSED`);
