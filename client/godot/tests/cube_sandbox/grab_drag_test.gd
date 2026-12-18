# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends SceneTree
## The grab/drag port, tested without the contract-entity-packet golden corpus: the 13-byte request and
## 5-byte reply codec (against hand-computed bytes from net/entity-packet.mjs), the STATE pose push, the
## Holds lifecycle (grab -> confirm -> release) with planted controls that must fail, and a scene-draw smoke
## test so the client's datagram routing and Holds wiring are exercised.
## Run, in godot/: godot --headless --path . --script res://tests/cube_sandbox/grab_drag_test.gd

const EntityPacket := preload("res://cube_sandbox/entity_packet.gd")
const Holds := preload("res://cube_sandbox/holds.gd")
const CubeFeed := preload("res://cube_sandbox/cube_feed.gd")
const FakeTransport := preload("fake_transport.gd")
const SCENE_PATH := "res://cube_sandbox/cube_sandbox.tscn"
const ZONE := 7777

var _problems := PackedStringArray()
var _checks := 0


func _initialize() -> void:
	_check_request_codec()
	_check_reply_codec()
	_check_state_push()
	_check_holds_lifecycle()
	_check_holds_controls()
	await _check_scene_draws()
	_finish()


func _expect(p_condition: bool, p_what: String) -> void:
	_checks += 1
	if not p_condition:
		_problems.append(p_what)


# ── codec: 13-byte request is action u8 then zone/gid/player big-endian u32 ──
func _check_request_codec() -> void:
	var bytes: PackedByteArray = EntityPacket.encode_request(EntityPacket.OP_GRAB, ZONE, 3, 101)
	# 7777 = 0x00001E61, gid 3 = 0x00000003, player 101 = 0x00000065; big-endian, most significant first.
	var expected := PackedByteArray([0x00, 0x00, 0x00, 0x1E, 0x61, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x65])
	_expect(bytes == expected, "request: encode_request bytes %s" % [bytes])
	_expect(bytes.size() == EntityPacket.REQUEST_SIZE, "request: size is not 13")
	# Planted control: a little-endian request must NOT match, or the codec is writing the wrong endianness.
	var little := PackedByteArray([0x00, 0x61, 0x1E, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x65, 0x00, 0x00, 0x00])
	_expect(bytes != little, "request CONTROL: big-endian request equals the little-endian one")


# ── codec: 5-byte reply is outcome u8 then gid big-endian u32 ──
func _check_reply_codec() -> void:
	var committed: Dictionary = EntityPacket.decode_reply(PackedByteArray([0x00, 0x00, 0x00, 0x00, 0x03]))
	_expect(committed.outcome == EntityPacket.OUTCOME_COMMITTED and committed.gid == 3, "reply: COMMITTED gid 3 %s" % [committed])
	var denied: Dictionary = EntityPacket.decode_reply(PackedByteArray([0x01, 0x00, 0x00, 0x04, 0xD2]))
	_expect(denied.outcome == EntityPacket.OUTCOME_DENIED and denied.gid == 1234, "reply: DENIED gid 1234 %s" % [denied])


# ── a STATE push reuses the 100-byte prop packet, stamped with a nonzero tick ──
func _check_state_push() -> void:
	var position := [300000, 90000, -150000]
	var bytes: PackedByteArray = EntityPacket.encode_state(3, 101, position, [0, 0, 0], ZONE, 5)
	_expect(bytes.size() == EntityPacket.SIZE, "state: size is not 100")
	var decoded: Dictionary = EntityPacket.decode(bytes)
	_expect(decoded.gid == 3, "state: gid")
	_expect(decoded.class_owner == (EntityPacket.CLASS_PROP << 24) | 101, "state: class_owner %d" % decoded.class_owner)
	_expect(decoded.sub_index == ZONE, "state: sub_index carries the zone")
	for axis in 3:
		_expect(decoded.position_micrometres[axis] == position[axis], "state: position %d" % axis)
	var prop: Dictionary = EntityPacket.decode_prop_payload(bytes)
	_expect(not prop.is_empty() and prop.tick == 5, "state: prop tick is not the stamped 5")
	_expect(prop.angular_velocity_codes == [0, 0, 0], "state: angular velocity is not at rest")
	# Planted control: an unstamped push (tick 0) must read as tick 0, so a real tick is distinguishable.
	var unstamped: Dictionary = EntityPacket.decode_prop_payload(EntityPacket.encode_state(3, 101, position, [0, 0, 0], ZONE, 0))
	_expect(unstamped.tick == 0, "state CONTROL: tick 0 push did not read as unstamped")


# ── Holds: grab -> COMMITTED -> holding -> release -> COMMITTED -> forgotten ──
func _check_holds_lifecycle() -> void:
	var recorder := _recorder()
	var holds: Object = recorder.holds
	holds.online = true
	holds.grab(ZONE, 3)
	_expect(recorder.sent == [[EntityPacket.OP_GRAB, ZONE, 3]], "holds: GRAB not sent, sent %s" % [recorder.sent])
	_expect(not holds.is_holding(ZONE, 3), "holds: holding before the grab is confirmed")
	holds.receive_reply(EntityPacket.OUTCOME_COMMITTED, 3)
	_expect(recorder.confirmed == [[ZONE, 3]], "holds: grab not confirmed")
	_expect(holds.is_holding(ZONE, 3), "holds: not holding after COMMITTED")
	holds.release(ZONE, 3)
	_expect(recorder.sent.has([EntityPacket.OP_RELEASE, ZONE, 3]), "holds: RELEASE not sent")
	holds.receive_reply(EntityPacket.OUTCOME_COMMITTED, 3)
	_expect(recorder.released == [[ZONE, 3]], "holds: release not reported")
	_expect(not holds.is_holding(ZONE, 3), "holds: still holding after the release committed")


# ── Holds controls: a denied grab and a timed-out grab must NOT leave a hold ──
func _check_holds_controls() -> void:
	var denied := _recorder()
	denied.holds.online = true
	denied.holds.grab(ZONE, 4)
	denied.holds.receive_reply(EntityPacket.OUTCOME_DENIED, 4)
	_expect(not denied.holds.is_holding(ZONE, 4), "holds CONTROL: a DENIED grab is holding")
	_expect(denied.lost == [[ZONE, 4]], "holds CONTROL: a DENIED grab did not report the loss")

	var timeout := _recorder()
	timeout.holds.online = true
	timeout.holds.grab(ZONE, 5)
	timeout.clock_ms[0] += Holds.REPLY_TIMEOUT_MS + 1
	timeout.holds.tick()
	_expect(timeout.lost == [[ZONE, 5]], "holds CONTROL: a timed-out grab did not report the loss")
	_expect(timeout.sent.has([EntityPacket.OP_RELEASE, ZONE, 5]), "holds CONTROL: a timed-out grab did not release")


## A Holds with recording callables and a mutable fake clock (clock_ms[0] is the current millisecond).
func _recorder() -> _Recorder:
	var sent: Array = []
	var confirmed: Array = []
	var lost: Array = []
	var released: Array = []
	var clock_ms: Array = [1000]
	var holds: Object = Holds.new()
	holds.clock = func() -> int: return clock_ms[0]
	holds.send_request = func(p_action: int, p_zone: int, p_gid: int) -> void: sent.append([p_action, p_zone, p_gid])
	holds.on_grab_confirmed = func(p_zone: int, p_gid: int) -> void: confirmed.append([p_zone, p_gid])
	holds.on_grab_lost = func(p_zone: int, p_gid: int) -> void: lost.append([p_zone, p_gid])
	holds.on_released = func(p_zone: int, p_gid: int) -> void: released.append([p_zone, p_gid])
	return _Recorder.new(holds, sent, confirmed, lost, released, clock_ms)


class _Recorder extends RefCounted:
	var holds: Object
	var sent: Array
	var confirmed: Array
	var lost: Array
	var released: Array
	var clock_ms: Array

	func _init(p_holds: Object, p_sent: Array, p_confirmed: Array, p_lost: Array, p_released: Array, p_clock: Array) -> void:
		holds = p_holds
		sent = p_sent
		confirmed = p_confirmed
		lost = p_lost
		released = p_released
		clock_ms = p_clock


# ── scene: the client parses, routes the feed, and draws the cubes it is sent ──
func _check_scene_draws() -> void:
	var scene: PackedScene = load(SCENE_PATH)
	if scene == null:
		_problems.append("scene: %s did not load" % SCENE_PATH)
		return
	var sandbox := scene.instantiate()
	sandbox.set("autostart", false)
	var transport := FakeTransport.new()
	root.add_child(sandbox)
	sandbox.call("start_with_transport", transport, "https://lab.test/zone", PackedStringArray())
	for gid in [1, 2, 3]:
		transport.pending_datagrams.append(_state_frame(gid))
	# A 5-byte reply for an untracked cube must be routed to Holds and dropped, not crash the client.
	transport.pending_datagrams.append(PackedByteArray([0x00, 0x00, 0x00, 0x00, 0x09]))
	for _frame in 30:
		await process_frame
		if transport.pending_datagrams.is_empty():
			break
	await process_frame
	var cubes: Dictionary = sandbox.call("cube_nodes")
	_expect(cubes.size() == 3, "scene: %d cubes drawn, wanted 3" % cubes.size())
	var third: Node3D = cubes.get("%d:3" % ZONE)
	_expect(third != null and third.position.is_equal_approx(Vector3(0.3, 0.09, -0.15)), "scene: cube 3 is not at its pose")
	_expect(int(sandbox.get("player")) != 0, "scene: the client has no player id")
	sandbox.queue_free()


func _state_frame(p_gid: int) -> PackedByteArray:
	return EntityPacket.encode({
		gid = p_gid,
		position_micrometres = [p_gid * 100000, 90000, -p_gid * 50000],
		velocity_codes = [0, 0, 0],
		acceleration_codes = [0, 0, 0],
		hlc = 0,
		class_owner = EntityPacket.CLASS_PROP << 24,
		sub_index = ZONE,
		rotation_codes = [0, 0, 0],
		payload = PackedByteArray(),
	})


func _finish() -> void:
	for problem in _problems:
		push_error(problem)
	print("grab/drag: %d checks, %d problems" % [_checks, _problems.size()])
	quit(0 if _problems.is_empty() else 1)
