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
