// Gates for a prop's payload in the page's packet codec (net/entity-packet.mjs). A prop's payload, bytes
// 62-97, is read and written only with net/entity_prop_payload.mjs, copied unchanged from
// contract-entity-packet: the prop's angular velocity, its tick, and reserved bytes written as zero.
// Another class's payload is not a prop's, so the codec reads no angular velocity or tick from it.
// Run: node net/prop-payload-gate.mjs

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { suite } from "./check.mjs";
import * as codec from "./entity-packet.mjs";
import { Class, PAYLOAD_LEN, PAYLOAD_OFFSET, decode, encode, quantAngVel } from "./entity-packet.mjs";
import { ANG_VEL_PER_RAD_PER_SECOND, PROP_OFF, readPropPayload } from "./entity_prop_payload.mjs";

const { test, run } = suite("prop payload gate");

const LARGEST_TICK = (1n << 64n) - 1n;
const EXTREME_ANG_VEL = [32767, -32768, -1];
const OTHER_CLASSES = Object.entries(Class).filter(([, value]) => value !== Class.prop);

const packetOf = (cls, fields = {}) => ({
	gid: 42, posUm: [1234567890123n, -9999n, 1n], vel: [100, -200, 32767], accel: [-1, 2, -1000],
	hlc: (123456n << 16n) | 7n, classOwner: (cls << 24) | 0x010203, subIndex: 9, rot: [10, -20, 30], ...fields,
});
const payloadBytes = (bytes) => [...bytes.subarray(PAYLOAD_OFFSET, PAYLOAD_OFFSET + PAYLOAD_LEN)];
const source = (name) => readFileSync(new URL(name, import.meta.url), "utf8");

test("a prop's angular velocity and tick go through encode and decode, and its reserved bytes are zero", () => {
	const bytes = encode(packetOf(Class.prop, { angVel: EXTREME_ANG_VEL, tick: LARGEST_TICK, payload: new Uint8Array(PAYLOAD_LEN).fill(0xab) }));
	assert.deepEqual(readPropPayload(bytes), { angVel: EXTREME_ANG_VEL, tick: LARGEST_TICK });
	const decoded = decode(bytes);
	assert.deepEqual([decoded.angVel, decoded.tick], [EXTREME_ANG_VEL, LARGEST_TICK]);
	assert.ok(bytes.subarray(PROP_OFF.RESERVED, PAYLOAD_OFFSET + PAYLOAD_LEN).every((value) => value === 0), "a reserved byte is not zero");
});

test("a prop with no angular velocity or tick given is encoded with zero in both", () => {
	const bytes = encode(packetOf(Class.prop));
	assert.deepEqual(readPropPayload(bytes), { angVel: [0, 0, 0], tick: 0n });
});

test("decode reads no angular velocity or tick from another class's payload, and keeps the payload as sent", () => {
	for (const [name, cls] of OTHER_CLASSES) {
		const decoded = decode(encode(packetOf(cls, { payload: new Uint8Array(PAYLOAD_LEN).fill(0xab) })));
		assert.deepEqual([decoded.angVel, decoded.tick], [[0, 0, 0], 0n], `class ${name}`);
		assert.ok(decoded.payload.every((value) => value === 0xab), `class ${name}: the payload changed`);
	}
});

test("encode writes no angular velocity or tick into another class's payload", () => {
	for (const [name, cls] of OTHER_CLASSES) {
		const bytes = encode(packetOf(cls, { angVel: [5, 6, 7], tick: 9n, payload: new Uint8Array(PAYLOAD_LEN).fill(0xab) }));
		assert.ok(payloadBytes(bytes).every((value) => value === 0xab), `class ${name}: the payload changed`);
	}
});

test("the page keeps no angular velocity offset or scale of its own: the copied codec is the only one", () => {
	assert.equal(codec.ANGVEL_PER_RADPS, undefined);
	assert.equal(codec.OFF.ANGVEL, undefined);
	assert.equal(quantAngVel(1), ANG_VEL_PER_RAD_PER_SECOND);
	assert.equal(quantAngVel(-1), -ANG_VEL_PER_RAD_PER_SECOND);
	assert.doesNotMatch(source("./entity-packet.mjs"), /ANGVEL|\b1024\b/, "entity-packet.mjs names its own angular velocity offset or scale");
	assert.doesNotMatch(source("./transport.mjs"), /writePropPayload/, "transport.mjs writes a prop's payload itself, not through encode");
});

await run();
