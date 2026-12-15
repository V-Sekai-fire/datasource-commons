# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## The 100-byte all-integer entity packet, read and written as V-Sekai-fire/contract-entity-packet
## and hidama's spec/Hidama/EntityPacket.lean define it. Little-endian; nothing on the wire is a float.
## The frame is Godot's own (Y-up, right-handed, -Z forward), so nothing here flips handedness.
## GDScript has no unsigned 64-bit int: hlc, tick, owner and epoch keep their bits in an int, and
## unsigned_decimal() prints them as the wire means them.

const SIZE := 100
const REPLY_SIZE := 5
const PAYLOAD_OFFSET := 62
const PAYLOAD_LENGTH := 36

const OFFSET_GID := 0
const OFFSET_POSITION := 4
const OFFSET_VELOCITY := 28
const OFFSET_ACCELERATION := 34
const OFFSET_HLC := 40
const OFFSET_CLASS_OWNER := 48
const OFFSET_SUB_INDEX := 52
const OFFSET_ROTATION := 56

const MICROMETRES_PER_METRE := 1000000.0

const CLASS_UNSET := 0
const CLASS_AVATAR := 1
const CLASS_TRACKED_PART := 2
const CLASS_PERSONA := 3
const CLASS_PROP := 4
const CLASS_CAMERA := 5
const CLASS_LIGHT := 6
const CLASS_NODE := 7
const CLASS_COMMAND := 128
## splitClassOwner's "not a class": the packet is dropped.
const CLASS_UNLISTED := -1

const PROP_OFFSET_ANGULAR_VELOCITY := 62
const PROP_OFFSET_TICK := 68

const HEARTBEAT_SUB_INDEX := 0x00240001
const HEARTBEAT_OFFSET_ZONE := 4
const HEARTBEAT_OFFSET_OWNER := 8
const HEARTBEAT_OFFSET_EPOCH := 16
const HEARTBEAT_OFFSET_TICK := 24
const HEARTBEAT_OFFSET_DURABLE_TICK := 32

## Authority request/reply framing (the gateway's WT datagram; big-endian, unlike the 100-byte packet).
## A 13-byte request is action u8 then zone/gid/player as big-endian u32; a REPLY_SIZE reply is
## outcome u8 then gid big-endian u32. Ports net/entity-packet.mjs encodeRequest / decodeReply.
const REQUEST_SIZE := 13

const OP_GRAB := 0
const OP_TAKE := 1
const OP_STATE := 2
const OP_RELEASE := 3
const OP_RESET := 4

const OUTCOME_COMMITTED := 0
const OUTCOME_DENIED := 1
const OUTCOME_CONFLICT := 2
const OUTCOME_ERR := 3
## REDIRECT (5) is above the carved 0..3 outcomes: the node reached is not the island's owner.
const OUTCOME_REDIRECT := 5

const SWING_CODES_PER_RADIAN := 32767.0 / PI
const TWIST_CODES_PER_RADIAN := 65536.0 / TAU


static func _triple_s64(p_bytes: PackedByteArray, p_offset: int) -> Array[int]:
	return [p_bytes.decode_s64(p_offset), p_bytes.decode_s64(p_offset + 8), p_bytes.decode_s64(p_offset + 16)]


static func _triple_s16(p_bytes: PackedByteArray, p_offset: int) -> Array[int]:
	return [p_bytes.decode_s16(p_offset), p_bytes.decode_s16(p_offset + 2), p_bytes.decode_s16(p_offset + 4)]


## A SIZE-byte packet as a Dictionary; positions stay whole micrometres.
static func decode(p_bytes: PackedByteArray) -> Dictionary:
	return {
		gid = p_bytes.decode_u32(OFFSET_GID),
		position_micrometres = _triple_s64(p_bytes, OFFSET_POSITION),
		velocity_codes = _triple_s16(p_bytes, OFFSET_VELOCITY),
		acceleration_codes = _triple_s16(p_bytes, OFFSET_ACCELERATION),
		hlc = p_bytes.decode_u64(OFFSET_HLC),
		class_owner = p_bytes.decode_u32(OFFSET_CLASS_OWNER),
		sub_index = p_bytes.decode_u32(OFFSET_SUB_INDEX),
		rotation_codes = _triple_s16(p_bytes, OFFSET_ROTATION),
		payload = p_bytes.slice(PAYLOAD_OFFSET, PAYLOAD_OFFSET + PAYLOAD_LENGTH),
	}


## A fresh SIZE-byte packet. The payload is copied as given; the two reserved tail bytes are zero.
static func encode(p_packet: Dictionary) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(SIZE)
	bytes.encode_u32(OFFSET_GID, p_packet.gid)
	for axis in 3:
		bytes.encode_s64(OFFSET_POSITION + 8 * axis, p_packet.position_micrometres[axis])
		bytes.encode_s16(OFFSET_VELOCITY + 2 * axis, p_packet.velocity_codes[axis])
		bytes.encode_s16(OFFSET_ACCELERATION + 2 * axis, p_packet.acceleration_codes[axis])
		bytes.encode_s16(OFFSET_ROTATION + 2 * axis, p_packet.rotation_codes[axis])
	bytes.encode_u64(OFFSET_HLC, p_packet.hlc)
	bytes.encode_u32(OFFSET_CLASS_OWNER, p_packet.class_owner)
	bytes.encode_u32(OFFSET_SUB_INDEX, p_packet.sub_index)
	var payload: PackedByteArray = p_packet.get("payload", PackedByteArray())
	for index in mini(payload.size(), PAYLOAD_LENGTH):
		bytes[PAYLOAD_OFFSET + index] = payload[index]
	return bytes


## The class byte of class_owner, or CLASS_UNLISTED.
static func class_of(p_class_owner: int) -> int:
	var class_byte := (p_class_owner >> 24) & 0xff
	match class_byte:
		CLASS_UNSET, CLASS_AVATAR, CLASS_TRACKED_PART, CLASS_PERSONA, CLASS_PROP, CLASS_CAMERA, CLASS_LIGHT, CLASS_NODE, CLASS_COMMAND:
			return class_byte
	return CLASS_UNLISTED


static func owner_of(p_class_owner: int) -> int:
	return p_class_owner & 0xffffff


## A prop's angular velocity codes and tick, or {} when the bytes are not a SIZE-byte prop.
static func decode_prop_payload(p_bytes: PackedByteArray) -> Dictionary:
	if p_bytes.size() != SIZE or class_of(p_bytes.decode_u32(OFFSET_CLASS_OWNER)) != CLASS_PROP:
		return {}
	return {
		angular_velocity_codes = _triple_s16(p_bytes, PROP_OFFSET_ANGULAR_VELOCITY),
		tick = p_bytes.decode_u64(PROP_OFFSET_TICK),
	}


## The island heartbeat (command type 1), or {} when the bytes are not one. The class byte comes
## first, because sub_index means something else in every other class.
static func decode_island_heartbeat(p_bytes: PackedByteArray) -> Dictionary:
	if p_bytes.size() != SIZE or class_of(p_bytes.decode_u32(OFFSET_CLASS_OWNER)) != CLASS_COMMAND:
		return {}
	if p_bytes.decode_u32(OFFSET_SUB_INDEX) != HEARTBEAT_SUB_INDEX:
		return {}
	return {
		zone = p_bytes.decode_u32(HEARTBEAT_OFFSET_ZONE),
		owner = p_bytes.decode_u64(HEARTBEAT_OFFSET_OWNER),
		epoch = p_bytes.decode_u64(HEARTBEAT_OFFSET_EPOCH),
		tick = p_bytes.decode_u64(HEARTBEAT_OFFSET_TICK),
		durable_tick = p_bytes.decode_u64(HEARTBEAT_OFFSET_DURABLE_TICK),
	}


## The 64 bits of an int read as unsigned, in decimal.
static func unsigned_decimal(p_value: int) -> String:
	if p_value >= 0:
		return str(p_value)
	var high := (p_value >> 32) & 0xffffffff
	var low := p_value & 0xffffffff
	var middle := (high % 10) * 0x100000000 + low
	var quotient := (high / 10) * 0x100000000 + middle / 10
	return str(quotient) + str(middle % 10)


## Unsigned compare of two 64-bit ticks held in ints.
static func unsigned_less(p_left: int, p_right: int) -> bool:
	return (p_left ^ (1 << 63)) < (p_right ^ (1 << 63))


static func position_metres(p_micrometres: Array) -> Vector3:
	return Vector3(p_micrometres[0], p_micrometres[1], p_micrometres[2]) / MICROMETRES_PER_METRE


## The three swing-twist codes as a Basis: swing about an axis in the XZ plane, after twist about +Y.
## Port of HidamaRot.codesToBasis (hidama net/rot.mjs).
static func rotation_basis(p_codes: Array) -> Basis:
	var swing := Vector3(p_codes[0] / SWING_CODES_PER_RADIAN, 0.0, p_codes[1] / SWING_CODES_PER_RADIAN)
	var twist := Basis(Vector3.UP, p_codes[2] / TWIST_CODES_PER_RADIAN)
	var swing_angle := swing.length()
	if swing_angle < 1e-9:
		return twist
	return Basis(swing / swing_angle, swing_angle) * twist


static func _put_be32(p_bytes: PackedByteArray, p_offset: int, p_value: int) -> void:
	var value := p_value & 0xffffffff
	p_bytes[p_offset] = (value >> 24) & 0xff
	p_bytes[p_offset + 1] = (value >> 16) & 0xff
	p_bytes[p_offset + 2] = (value >> 8) & 0xff
	p_bytes[p_offset + 3] = value & 0xff


static func _get_be32(p_bytes: PackedByteArray, p_offset: int) -> int:
	return (p_bytes[p_offset] << 24) | (p_bytes[p_offset + 1] << 16) | (p_bytes[p_offset + 2] << 8) | p_bytes[p_offset + 3]


## A REQUEST_SIZE request: action u8, then zone/gid/player big-endian u32. Port of encodeRequest.
static func encode_request(p_action: int, p_zone: int, p_gid: int, p_player: int) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(REQUEST_SIZE)
	bytes[0] = p_action & 0xff
	_put_be32(bytes, 1, p_zone)
	_put_be32(bytes, 5, p_gid)
	_put_be32(bytes, 9, p_player)
	return bytes


## {outcome, gid} from a REPLY_SIZE reply (outcome u8 + gid big-endian u32). Port of decodeReply.
static func decode_reply(p_bytes: PackedByteArray) -> Dictionary:
	return {
		outcome = p_bytes[0] if p_bytes.size() >= 1 else OUTCOME_ERR,
		gid = _get_be32(p_bytes, 1) if p_bytes.size() >= REPLY_SIZE else 0,
	}


## A STATE pose push: a full SIZE-byte prop EntityPacket this session owns, stamped with the island
## tick (nonzero; 0 means unstamped). subIndex carries the island zone back to the authority, so a
## multi-island node routes the push to the right island. Mirrors transport.mjs sendState; reuses the
## 100-byte packet (its zero fields cost nothing — the wire/store compress them).
static func encode_state(p_gid: int, p_player: int, p_position_micrometres: Array, p_rotation_codes: Array,
		p_zone: int, p_tick: int) -> PackedByteArray:
	var bytes := encode({
		gid = p_gid,
		position_micrometres = p_position_micrometres,
		velocity_codes = [0, 0, 0],
		acceleration_codes = [0, 0, 0],
		rotation_codes = p_rotation_codes,
		hlc = 0,
		class_owner = (CLASS_PROP << 24) | (p_player & 0xffffff),
		sub_index = p_zone & 0xffffffff,
	})
	# encode() zero-fills, so the prop payload's angular velocity (bytes 62-67) is already at rest; only
	# the tick at PROP_OFFSET_TICK needs stamping. Set here rather than in encode() so the decode→encode
	# round trip (which carries the tick inside `payload`) is left untouched.
	bytes.encode_u64(PROP_OFFSET_TICK, p_tick)
	return bytes
