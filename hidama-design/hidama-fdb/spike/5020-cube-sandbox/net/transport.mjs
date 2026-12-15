// WebTransport client to the fdbserver netphys authority (S0). Datagrams only: the client sends
// 13-byte GRAB/TAKE/RELEASE requests and receives three datagram kinds back, told apart by size and
// then by class: a 100-byte EntityPacket on the STATE feed, a 100-byte heartbeat (a command of type 1),
// or a 5-byte authority reply to a request. The fz_ca self-signed leaf is pinned with
// serverCertificateHashes, so no public CA is needed.

import {
	SIZE, OFF, REPLY_SIZE, Class, Outcome,
	decode, decodeReply, encode, encodeRequest, splitClassOwner,
} from "./entity-packet.mjs";
import { decodeIslandHeartbeat } from "./entity_heartbeat.mjs";
import { pushTickAt } from "./held-cube-prediction.mjs";
import { resolveCertHashes, resolveOwner } from "./config.mjs";

export const Status = Object.freeze({ down: "down", connecting: "connecting", reconnecting: "reconnecting", up: "up" });

// A request with no reply this long is lost: the page lets the grab go, and the transport forgets it.
export const REPLY_TIMEOUT_MS = 1500;

// A page with no session starts its next attempt this long after the last one fails, plus up to 25% jitter
// so pages returning after a redeploy don't retry in lockstep. It never backs off: each attempt asks
// discovery for the island's owner, so a new owner is reached one interval after the attempt in flight fails.
export const RECONNECT_INTERVAL_MS = 500;

// The browser drops a datagram it could not send in this long (three 64 Hz ticks), so a stale pose never
// delays what is queued behind it. Requests share the queue: Holds lets a dropped GRAB go after
// REPLY_TIMEOUT_MS and sends RELEASE, and sends a dropped RELEASE again.
export const DATAGRAM_MAX_AGE_MS = 47;

// Ask the browser to drop stale datagrams where it can; a browser that refuses keeps its own limit.
function limitDatagramAge(datagrams) {
	try {
		if ("outgoingMaxAge" in datagrams) datagrams.outgoingMaxAge = DATAGRAM_MAX_AGE_MS;
	} catch (_e) { /* refused: the session works without it */ }
}

// Sort an incoming datagram to its handler by its exact size, then by its class: the wire has no tag
// byte. A datagram of any other size reaches no handler, so it can never become a cube or a reply.
export function routeDatagram(bytes, handlers) {
	switch (bytes.length) {
		case SIZE: routePacket(bytes, handlers); break;
		case REPLY_SIZE: handlers.onReply?.(decodeReply(bytes)); break;
		default: break;
	}
}

// A command reuses the pose bytes as data, so of the commands only the heartbeat is read, and an
// unlisted class byte is no class.
function routePacket(bytes, handlers) {
	const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
	switch (splitClassOwner(view.getUint32(OFF.CLASS_OWNER, true))?.cls) {
		case undefined: break;
		case Class.command: {
			const heartbeat = decodeIslandHeartbeat(bytes);
			if (heartbeat) handlers.onHeartbeat?.(heartbeat);
			break;
		}
		default: handlers.onState?.(decode(bytes)); break;
	}
}

export class NetphysClient {
	constructor(config, handlers = {}) {
		this.config = config;
		this.handlers = handlers;
		this.transport = null;
		this.writer = null;
		this.status = Status.down;
		this.closed = false;
		this.attempt = 0;      // consecutive failed attempts, for the "attempt N" banner
		this.retryTimer = null;
		// The effective owner endpoint for this.config.zone, resolved from discovery each connect and on a
		// redirect. Starts as the baked gateway so a no-discovery / routing-off deploy is unchanged.
		this.target = { url: config.url, discoveryUrl: config.discoveryUrl };
		// A reply carries only its gid, and gids repeat across islands, so each request's island and action
		// wait here (oldest first per gid) for the reply that answers it. netphysd answers each request for
		// an island it hosts once; a request lost or left unanswered ages out, and a dropped session forgets all.
		this.pendingRequests = new Map();
		// Replies are routed through here so a REDIRECT is handled by the transport, not the app.
		this.routeHandlers = {
			onState: (p) => this.handlers.onState?.(p),
			onHeartbeat: (heartbeat) => this.handlers.onHeartbeat?.(heartbeat),
			onReply: (r) => this.onReply(r),
		};
	}

	// A REDIRECT means this node is not the island's owner: re-resolve the owner and reconnect there. Any
	// other reply is the app's. The guard stops a redirect storm if resolution keeps pointing back.
	onReply(r) {
		const request = this.takePendingRequest(r.gid);
		if (r.outcome === Outcome.REDIRECT) {
			if (!this.redirecting) { this.redirecting = true; this.reconnectToOwner(); }
			return;
		}
		this.handlers.onReply?.({ ...r, zone: request?.zone, action: request?.action });
	}

	now() { return performance.now(); }

	// The open requests for `gid`, oldest first, without those older than REPLY_TIMEOUT_MS.
	openRequests(gid) {
		const nowMs = this.now();
		const open = (this.pendingRequests.get(gid) ?? []).filter((request) => nowMs - request.sentAtMs <= REPLY_TIMEOUT_MS);
		if (open.length) this.pendingRequests.set(gid, open); else this.pendingRequests.delete(gid);
		return open;
	}

	// The oldest open request for `gid`; undefined when none is open, so a late reply never acts on a
	// guessed island.
	takePendingRequest(gid) {
		const open = this.openRequests(gid);
		const answered = open.shift();
		if (!open.length) this.pendingRequests.delete(gid);
		return answered;
	}

	rememberPendingRequest(gid, zone, action) {
		this.pendingRequests.set(gid, [...this.openRequests(gid), { zone, action, sentAtMs: this.now() }]);
	}

	async reconnectToOwner() {
		try { await this.transport?.close(); } catch (_e) { /* already gone */ }
		this.transport = null; this.writer = null;
		this.pendingRequests.clear();
		if (!this.closed) this.connect();
	}

	setStatus(s) { this.status = s; this.handlers.onStatus?.(s); }

	async connect() {
		if (typeof WebTransport === "undefined") { this.setStatus(Status.down); return false; }
		this.setStatus(this.attempt === 0 ? Status.connecting : Status.reconnecting);
		try {
			// Resolve the island's owner endpoint from discovery (the lease is the routing directory) so the
			// connect goes straight to the owner; falls back to the baked gateway when routing is off or
			// discovery is absent. This is also the reconnect path after a REDIRECT.
			const owner = await resolveOwner(this.config, this.config.zone);
			this.target = owner
				? { url: owner.url, discoveryUrl: owner.discoveryUrl }
				: { url: this.config.url, discoveryUrl: this.config.discoveryUrl };
			this.redirecting = false;
			// Re-fetched EVERY attempt from the OWNER's discovery: the fz_ca leaf rotates and a redeploy mints
			// a new one, so a stale pinned hash must never wedge reconnect.
			const hashes = await resolveCertHashes({ discoveryUrl: this.target.discoveryUrl, certHashB64Url: this.config.certHashB64Url });
			const opts = hashes ? { serverCertificateHashes: hashes } : {};
			const wt = new WebTransport(this.target.url, opts);
			await wt.ready;
			limitDatagramAge(wt.datagrams);
			this.transport = wt;
			this.writer = wt.datagrams.writable.getWriter();
			this.attempt = 0;
			this.setStatus(Status.up);
			this.pumpDatagrams(wt.datagrams.readable);
			wt.closed.catch(() => {}).finally(() => this.onDrop());
			return true;
		} catch (_e) { this.scheduleReconnect(); return false; }
	}

	async pumpDatagrams(readable) {
		const reader = readable.getReader();
		try {
			for (;;) {
				const { value, done } = await reader.read();
				if (done) break;
				if (value) routeDatagram(new Uint8Array(value), this.routeHandlers);
			}
		} catch (_e) { /* reader torn down on drop */ }
	}

	onDrop() { this.scheduleReconnect(); }

	// Tear the dead session down and queue the next attempt one RECONNECT_INTERVAL_MS out. The guard keeps a
	// single pending timer even when both the failed write and wt.closed report the same drop.
	scheduleReconnect() {
		this.transport = null; this.writer = null;
		this.pendingRequests.clear();
		if (this.closed || this.retryTimer) return;
		const delay = RECONNECT_INTERVAL_MS + Math.floor(Math.random() * RECONNECT_INTERVAL_MS * 0.25);
		this.attempt++;
		this.setStatus(Status.reconnecting);
		this.retryTimer = setTimeout(() => { this.retryTimer = null; if (!this.closed) this.connect(); }, delay);
	}

	// Fire one GRAB/TAKE/RELEASE/RESET for a cube of island `zone`; drops silently when the link is down.
	async send(action, gid, player, zone = this.config.zone) {
		if (!this.writer) return false;
		this.rememberPendingRequest(gid, zone, action);
		try { await this.writer.write(encodeRequest(action, zone, gid, player)); return true; }
		catch (_e) { this.onDrop(); return false; }
	}

	// Push the transform of a cube this session holds: a full 100-byte EntityPacket upstream. The
	// authority verifies the sender owns the gid (STATE op), commits it, and rebroadcasts on the feed.
	// The push carries the page's tick at `nowMs`, when its pose was taken, so the authority can order
	// and space the pushes it receives.
	async sendState(gid, player, posUm, vel, rot, zone = this.config.zone, nowMs = this.now()) {
		if (!this.writer) return false;
		// subIndex carries the island zone back to the authority (it stamped it on the STATE feed), so a
		// multi-island node routes this push to the right island -- the (subIndex, gid) contract.
		const bytes = encode({
			gid, posUm, vel, accel: [0, 0, 0], hlc: 0n,
			classOwner: (Class.prop << 24) | (player & 0xffffff), subIndex: zone >>> 0, rot, tick: pushTickAt(nowMs),
		});
		try { await this.writer.write(bytes); return true; } catch (_e) { this.onDrop(); return false; }
	}

	async close() {
		this.closed = true;
		if (this.retryTimer) { clearTimeout(this.retryTimer); this.retryTimer = null; }
		try { await this.transport?.close(); } catch (_e) { /* already gone */ }
		this.transport = null; this.writer = null;
	}
}
