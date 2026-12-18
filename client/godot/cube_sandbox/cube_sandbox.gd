# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends Node3D
## The cube sandbox: hidama's two-browser cube demo as a Godot client. Reads the server from the page
## address, pins the server's certificate from discovery, opens a WebTransport session, draws every cube of
## the STATE feed at its authoritative pose, and lets the player grab a cube and drag it: a 13-byte GRAB,
## then STATE pose pushes while held, then a 13-byte RELEASE (hidama net/holds.mjs + transport.mjs). The
## authority owns the cube, so a dragged cube moves when the authority commits the push and echoes it on the
## feed.

const EntityPacket := preload("entity_packet.gd")
const Config := preload("cube_sandbox_config.gd")
const Transport := preload("cube_sandbox_transport.gd")
const CubeFeed := preload("cube_feed.gd")
const Holds := preload("holds.gd")

const CUBE_SIZE_METRES := 0.18
const RECONNECT_INTERVAL_SECONDS := 0.5
## A hung discovery endpoint must not hold the connect on "connecting" for ever.
const DISCOVERY_TIMEOUT_SECONDS := 2.5
const CUBE_HUES := 12
## The page's opening view and light, in the canonical frame (the page's Babylon values with Z negated).
const CAMERA_POSITION := Vector3(1.03, 3.01, 3.84)
const CAMERA_TARGET := Vector3(0, 0.9, 0)
const SUN_DIRECTION := Vector3(-0.5, -1.0, 0.4)

const TICK_HZ := 64
## A keyframe even with no movement keeps a late joiner and the authority's hold lease (500 ms) fed.
const KEYFRAME_INTERVAL_MS := 250
## Push once the held pose has moved at least this far, so a still hold is quiet between keyframes.
const POSITION_EPSILON_METRES := 0.001

enum Phase { IDLE, DISCOVERING, CONNECTING, UP, WAITING }

## False in tests, which hand over their own transport with start_with_transport().
@export var autostart := true

var configuration := {}
var transport: Object
var feed := CubeFeed.new()
var holds := Holds.new()
## This client's player id: a nonzero 24-bit value (the owner field of a prop's class_owner).
var player := 0
var _phase := Phase.IDLE
var _retry_seconds := 0.0
var _cubes := {}
var _cube_mesh := BoxMesh.new()
## The cube being dragged: { zone, gid, plane: Plane, target_metres: Vector3, owed: bool, last_push_ms: int,
## last_pushed_metres: Vector3 }, or {} when nothing is held.
var _held := {}

@onready var _cube_parent: Node3D = $Cubes
@onready var _status: Label = $Interface/Status
@onready var _discovery: HTTPRequest = $Discovery
@onready var _camera: Camera3D = $Camera


func _ready() -> void:
	_cube_mesh.size = Vector3.ONE * CUBE_SIZE_METRES
	$Camera.look_at_from_position(CAMERA_POSITION, CAMERA_TARGET)
	$Sun.look_at_from_position(Vector3.ZERO, SUN_DIRECTION)
	_discovery.timeout = DISCOVERY_TIMEOUT_SECONDS
	_discovery.request_completed.connect(_on_discovery_completed)
	player = _new_player_id()
	_wire_holds()
	if not autostart:
		return
	configuration = Config.from_page()
	transport = Transport.new()
	if configuration.url.is_empty():
		_show(Config.SERVER_MISSING_MESSAGE)
		return
	if not transport.is_supported():
		_show("This build has no WebTransport.")
		return
	_begin_attempt()


## A nonzero 24-bit player id. gid 0 names no cube and owner 0 is unset, so both avoid zero.
func _new_player_id() -> int:
	return (randi() & 0xffffff) | 1


func _wire_holds() -> void:
	holds.send_request = func(p_action: int, p_zone: int, p_gid: int) -> void:
		if transport != null:
			transport.send_datagram(EntityPacket.encode_request(p_action, p_zone, p_gid, player))
	holds.on_grab_confirmed = func(_p_zone: int, _p_gid: int) -> void:
		# The authority reset the hold to the grab pose; a push is owed at once.
		if not _held.is_empty():
			_held.owed = true
	holds.on_grab_lost = _on_hold_ended
	holds.on_released = _on_hold_ended


func _on_hold_ended(p_zone: int, p_gid: int) -> void:
	if not _held.is_empty() and _held.zone == p_zone and _held.gid == p_gid:
		_held = {}


## Starts on a given transport, skipping discovery.
func start_with_transport(p_transport: Object, p_url: String, p_certificate_hashes: PackedStringArray) -> void:
	if not is_node_ready():
		await ready
	transport = p_transport
	configuration = Config.from_query("", "")
	configuration.url = p_url
	_open_session(p_certificate_hashes)


## "zone:gid" -> the cube's node.
func cube_nodes() -> Dictionary:
	return _cubes


func _show(p_text: String) -> void:
	_status.text = p_text
	if not p_text.is_empty():
		print("cube sandbox: ", p_text)


# A manual ?cert= pin wins; otherwise the leaf hash is fetched every attempt, since a redeploy rotates it.
func _begin_attempt() -> void:
	if not configuration.certificate_hash.is_empty():
		_open_session(PackedStringArray([configuration.certificate_hash]))
	elif configuration.discovery_url.is_empty():
		_open_session(PackedStringArray())
	else:
		_phase = Phase.DISCOVERING
		_show("Asking discovery for the certificate…")
		if _discovery.request(configuration.discovery_url) != OK:
			_open_session(PackedStringArray())


func _on_discovery_completed(p_result: int, p_code: int, _headers: PackedStringArray, p_body: PackedByteArray) -> void:
	var hashes := PackedStringArray()
	if p_result == HTTPRequest.RESULT_SUCCESS and p_code == 200:
		hashes = Config.certificate_hashes_from_discovery(p_body.get_string_from_utf8())
	# Discovery unreachable: connect unpinned and let the handshake decide, as the page does.
	_open_session(hashes)


func _open_session(p_certificate_hashes: PackedStringArray) -> void:
	_phase = Phase.CONNECTING
	_show("Connecting…")
	if transport.connect_to_url(configuration.url, p_certificate_hashes) != OK:
		_wait_and_retry()


func _wait_and_retry() -> void:
	transport.close()
	holds.session_lost()
	_held = {}
	_phase = Phase.WAITING
	_retry_seconds = RECONNECT_INTERVAL_SECONDS * (1.0 + randf() * 0.25)
	_show("Reconnecting…")


func _process(p_delta: float) -> void:
	match _phase:
		Phase.CONNECTING, Phase.UP:
			_poll_session()
		Phase.WAITING:
			_retry_seconds -= p_delta
			if _retry_seconds <= 0.0:
				if autostart:
					_begin_attempt()
				else:
					_open_session(PackedStringArray())
	holds.tick()
	_push_held_state()
	_draw_cubes()


func _poll_session() -> void:
	transport.poll()
	match transport.get_status():
		Transport.Status.UP:
			if _phase != Phase.UP:
				_phase = Phase.UP
				feed.forget_ticks()
				holds.session_up()
				_show("")
			for datagram: PackedByteArray in transport.take_datagrams():
				_route_datagram(datagram)
		Transport.Status.CONNECTING:
			pass
		_:
			_wait_and_retry()


## A 100-byte datagram is a STATE/heartbeat packet for the feed; a 5-byte one is an authority reply.
func _route_datagram(p_bytes: PackedByteArray) -> void:
	match p_bytes.size():
		EntityPacket.SIZE:
			feed.receive_datagram(p_bytes)
		EntityPacket.REPLY_SIZE:
			var reply := EntityPacket.decode_reply(p_bytes)
			holds.receive_reply(reply.outcome, reply.gid)
		_:
			pass  # no other size is on the wire


# ── grab and drag ──
func _unhandled_input(p_event: InputEvent) -> void:
	if p_event is InputEventMouseButton and p_event.button_index == MOUSE_BUTTON_LEFT:
		if p_event.pressed:
			_try_grab(p_event.position)
		else:
			_release_held()
	elif p_event is InputEventMouseMotion and not _held.is_empty():
		_held.target_metres = _drag_target(p_event.position)


## Raycast from the camera through the screen point; grab the cube it hits.
func _try_grab(p_screen_point: Vector2) -> void:
	if _phase != Phase.UP:
		return
	var hit := _pick_cube(p_screen_point)
	if hit.is_empty():
		return
	var position_metres: Vector3 = hit.node.global_position
	_held = {
		zone = hit.zone,
		gid = hit.gid,
		plane = Plane(-_camera.global_basis.z, position_metres),
		target_metres = position_metres,
		owed = false,
		last_push_ms = 0,
		last_pushed_metres = position_metres,
	}
	holds.grab(hit.zone, hit.gid)


func _release_held() -> void:
	if _held.is_empty():
		return
	holds.release(_held.zone, _held.gid)
	_held = {}


## The cube under a screen point: { node, zone, gid }, or {} when the ray hits none.
func _pick_cube(p_screen_point: Vector2) -> Dictionary:
	var space := get_world_3d().direct_space_state
	if space == null:
		return {}
	var from := _camera.project_ray_origin(p_screen_point)
	var to := from + _camera.project_ray_normal(p_screen_point) * 1000.0
	var query := PhysicsRayQueryParameters3D.create(from, to)
	var hit := space.intersect_ray(query)
	if hit.is_empty() or not (hit.collider is Node):
		return {}
	var body: Node = hit.collider
	if not body.has_meta("zone"):
		return {}
	return { node = body.get_parent(), zone = int(body.get_meta("zone")), gid = int(body.get_meta("gid")) }


## A screen point projected onto the drag plane (through the grab pose, facing the camera).
func _drag_target(p_screen_point: Vector2) -> Vector3:
	if _held.is_empty():
		return Vector3.ZERO
	var from := _camera.project_ray_origin(p_screen_point)
	var direction := _camera.project_ray_normal(p_screen_point)
	var crossed: Variant = _held.plane.intersects_ray(from, direction)
	return crossed if crossed is Vector3 else _held.target_metres


## Push the held cube's pose when a push is owed, it has moved, or a keyframe is due. Mirrors the page's
## held-cube-prediction gate loosely: the authority dead-reckons between pushes, so a still hold is quiet.
func _push_held_state() -> void:
	if _held.is_empty() or transport == null or not holds.is_holding(_held.zone, _held.gid):
		return
	var now_ms := Time.get_ticks_msec()
	var moved: bool = _held.target_metres.distance_to(_held.last_pushed_metres) >= POSITION_EPSILON_METRES
	var keyframe_due: bool = now_ms - int(_held.last_push_ms) >= KEYFRAME_INTERVAL_MS
	if not (_held.owed or moved or keyframe_due):
		return
	var rotation_codes := _held_rotation_codes()
	var position_micrometres := _metres_to_micrometres(_held.target_metres)
	transport.send_datagram(EntityPacket.encode_state(
			_held.gid, player, position_micrometres, rotation_codes, _held.zone, _push_tick(now_ms)))
	_held.owed = false
	_held.last_push_ms = now_ms
	_held.last_pushed_metres = _held.target_metres


## The held cube's last authoritative rotation (dragging moves it, it does not turn), zeros if unknown.
func _held_rotation_codes() -> Array:
	var cube: Dictionary = feed.cubes.get(CubeFeed.key(_held.zone, _held.gid), {})
	return cube.get("rotation_codes", [0, 0, 0])


static func _metres_to_micrometres(p_metres: Vector3) -> Array:
	return [
		int(round(p_metres.x * EntityPacket.MICROMETRES_PER_METRE)),
		int(round(p_metres.y * EntityPacket.MICROMETRES_PER_METRE)),
		int(round(p_metres.z * EntityPacket.MICROMETRES_PER_METRE)),
	]


## The island tick at now_ms, counted from 1 (0 means the push is not stamped). Port of pushTickAt.
static func _push_tick(p_now_ms: int) -> int:
	return (p_now_ms * TICK_HZ) / 1000 + 1


func _draw_cubes() -> void:
	for cube_key: String in feed.cubes:
		var cube: Dictionary = feed.cubes[cube_key]
		var node: MeshInstance3D = _cubes.get(cube_key)
		if node == null:
			node = _new_cube(cube)
			_cubes[cube_key] = node
		node.transform = Transform3D(EntityPacket.rotation_basis(cube.rotation_codes),
				EntityPacket.position_metres(cube.position_micrometres))


func _new_cube(p_cube: Dictionary) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.name = "Cube_%d_%d" % [p_cube.zone, p_cube.gid]
	node.mesh = _cube_mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = Color.from_hsv(float((p_cube.gid - 1) % CUBE_HUES) / CUBE_HUES, 0.6, 0.9)
	node.material_override = material
	# A static body with the cube's box so a camera ray can pick it for grabbing; it carries the cube's
	# identity so the pick maps straight back to (zone, gid).
	var body := StaticBody3D.new()
	body.set_meta("zone", p_cube.zone)
	body.set_meta("gid", p_cube.gid)
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3.ONE * CUBE_SIZE_METRES
	collision.shape = shape
	body.add_child(collision)
	node.add_child(body)
	_cube_parent.add_child(node)
	return node
