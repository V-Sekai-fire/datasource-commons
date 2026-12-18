# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## The authoritative STATE feed: the latest pose of every cube, keyed by (island zone, gid) because gids
## repeat across islands. Datagrams are routed as hidama's net/transport.mjs routes them: by exact size,
## then by class. Poses are drawn as received; the page's Makima dead reckoning is not ported yet.

const EntityPacket := preload("entity_packet.gd")

## "zone:gid" -> {zone, gid, position_micrometres, rotation_codes, owner, tick}
var cubes := {}
var last_heartbeat := {}


static func key(p_zone: int, p_gid: int) -> String:
	return "%d:%d" % [p_zone, p_gid]


func receive_datagram(p_bytes: PackedByteArray) -> void:
	match p_bytes.size():
		EntityPacket.SIZE:
			_receive_packet(p_bytes)
		EntityPacket.REPLY_SIZE:
			pass # grab replies come with grab and drag
		_:
			pass # no other size is on the wire


func _receive_packet(p_bytes: PackedByteArray) -> void:
	match EntityPacket.class_of(p_bytes.decode_u32(EntityPacket.OFFSET_CLASS_OWNER)):
		EntityPacket.CLASS_UNLISTED:
			pass
		EntityPacket.CLASS_COMMAND:
			# A command reuses the pose bytes as data; of the commands only the heartbeat is read.
			var heartbeat := EntityPacket.decode_island_heartbeat(p_bytes)
			if not heartbeat.is_empty():
				last_heartbeat = heartbeat
		_:
			_receive_state(p_bytes)


func _receive_state(p_bytes: PackedByteArray) -> void:
	var packet := EntityPacket.decode(p_bytes)
	if packet.gid == 0:
		return # gid 0 names no cube
	var prop := EntityPacket.decode_prop_payload(p_bytes)
	var tick: int = prop.get("tick", 0)
	var cube_key := key(packet.sub_index, packet.gid)
	var known: Dictionary = cubes.get(cube_key, {})
	# Datagrams reorder: a frame strictly behind the newest island tick taken for this cube is stale.
	if not known.is_empty() and EntityPacket.unsigned_less(tick, known.tick):
		return
	cubes[cube_key] = {
		zone = packet.sub_index,
		gid = packet.gid,
		position_micrometres = packet.position_micrometres,
		rotation_codes = packet.rotation_codes,
		owner = EntityPacket.owner_of(packet.class_owner),
		tick = tick,
	}


## After a reconnect the island's ticks may have started again, so every cube takes its next frame.
func forget_ticks() -> void:
	for cube: Dictionary in cubes.values():
		cube.tick = 0
