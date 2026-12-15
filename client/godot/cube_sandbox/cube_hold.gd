# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## A pointer hold on one cube, as hidama's page holds one (net/drag-plane.mjs, net/holds.mjs, net/transport.mjs),
## in the canonical wire frame: Godot's frame, so no axis flips. The drag plane passes through the grabbed point
## and faces the camera, so the hand starts exactly at the cube and a grab moves nothing (hidama-netphysd#94).

const EntityPacket := preload("entity_packet.gd")

const OP_GRAB := 0
const OP_STATE := 2
const OP_RELEASE := 3
## Puts an island's cubes back at their start (the page's "Reset positions"); gid 0.
const OP_RESET := 4
const OUTCOME_COMMITTED := 0
const REQUEST_SIZE := 13
const TICK_HZ := 64
## Full scale of a velocity code: 500000 µm a tick (net/entity-packet.mjs V_MAX_UM_PER_TICK).
const VELOCITY_MAX_MICROMETRES_PER_TICK := 500000.0
const RELEASE_RETRIES := 3
const RELEASE_RETRY_SECONDS := 0.5

var zone := 0
var gid := 0
var committed := false
## The drag plane, and the cube's offset from the grabbed point, so the hand is the cube's position.
var plane := Plane()
var offset := Vector3.ZERO
var hand := Vector3.ZERO
var velocity := Vector3.ZERO
var rotation_codes: Array = [0, 0, 0]


## Starts this hold on the cube at p_cube_position, grabbed at p_grab_point, seen by a camera looking along
## p_camera_forward.
func setup(p_zone: int, p_gid: int, p_cube_position: Vector3, p_grab_point: Vector3,
		p_camera_forward: Vector3, p_rotation_codes: Array) -> RefCounted:
	zone = p_zone
	gid = p_gid
	plane = Plane(-p_camera_forward.normalized(), p_grab_point)
	offset = p_cube_position - p_grab_point
	hand = p_cube_position
	rotation_codes = p_rotation_codes
	return self


## The hand for a pointer ray, or the last hand when the ray misses the plane (looking along it).
func hand_for(p_ray_origin: Vector3, p_ray_direction: Vector3) -> Vector3:
	var hit: Variant = plane.intersects_ray(p_ray_origin, p_ray_direction)
	if hit == null:
		return hand
	return (hit as Vector3) + offset


## 13 bytes: action u8, then zone, gid and player as big-endian u32 (net/entity-packet.mjs encodeRequest).
static func request(p_action: int, p_zone: int, p_gid: int, p_player: int) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(REQUEST_SIZE)
	bytes[0] = p_action & 0xff
	var words := [p_zone, p_gid, p_player]
	for word in 3:
		for index in 4:
			bytes[1 + 4 * word + index] = (int(words[word]) >> (24 - 8 * index)) & 0xff
	return bytes


## A reply: outcome u8, then gid as a big-endian u32.
static func reply(p_bytes: PackedByteArray) -> Dictionary:
	if p_bytes.size() != EntityPacket.REPLY_SIZE:
		return {}
	return { outcome = p_bytes[0], gid = (p_bytes[1] << 24) | (p_bytes[2] << 16) | (p_bytes[3] << 8) | p_bytes[4] }


## A m/s velocity as an Int16 per-axis code.
static func velocity_code(p_metres_per_second: float) -> int:
	var code := roundi(p_metres_per_second / TICK_HZ * EntityPacket.MICROMETRES_PER_METRE
			/ VELOCITY_MAX_MICROMETRES_PER_TICK * 32767.0)
	return clampi(code, -32768, 32767)


## The held cube's pose pushed upstream: a prop packet owned by p_player, in island zone, stamped with p_tick.
func push(p_player: int, p_tick: int) -> PackedByteArray:
	var position_micrometres: Array[int] = []
	var velocity_codes: Array[int] = []
	for axis in 3:
		position_micrometres.append(roundi(hand[axis] * EntityPacket.MICROMETRES_PER_METRE))
		velocity_codes.append(velocity_code(velocity[axis]))
	var bytes := EntityPacket.encode({
		gid = gid, position_micrometres = position_micrometres, velocity_codes = velocity_codes,
		acceleration_codes = [0, 0, 0], hlc = 0, rotation_codes = rotation_codes,
		class_owner = (EntityPacket.CLASS_PROP << 24) | (p_player & 0xffffff), sub_index = zone,
	})
	bytes.encode_u64(EntityPacket.PROP_OFFSET_TICK, p_tick)
	return bytes
