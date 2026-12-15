# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## The client's holds on cubes, each kept until the authority has let it go. Port of hidama net/holds.mjs:
## netphysd keeps a hold until a RELEASE commits, and GRAB, RELEASE and their replies are single datagrams,
## so a lost reply, a lost RELEASE or a dropped session would leave a cube hanging. Holds sends RELEASE in
## each of those cases. A 5-byte reply names only its gid, so the oldest open request for that gid supplies
## the zone and action it lacks; the cube's state then decides: any COMMITTED confirms an open grab, a GRAB
## reply that is not COMMITTED takes it back, and a grab the client let go of is released anyway.
##
## Timeouts are driven by tick(now_ms), called each frame, rather than scene timers, so this stays a plain
## RefCounted the tests can drive with a fake clock.

const EntityPacket := preload("entity_packet.gd")

const REPLY_TIMEOUT_MS := 1500
const RELEASE_RETRIES := 3
const RELEASE_RETRY_MS := 500
## A grab the client let go of is remembered this long, so a COMMITTED that arrives later is still released.
const ABANDONED_GRAB_MS := 10000

enum State { GRABBING, HOLDING, RELEASING, ORPHANED }

## send_request.call(action: int, zone: int, gid: int) writes one 13-byte request.
var send_request: Callable
var on_grab_confirmed := func(_zone: int, _gid: int) -> void: pass
var on_grab_lost := func(_zone: int, _gid: int) -> void: pass
var on_released := func(_zone: int, _gid: int) -> void: pass
## Overridable in tests for a deterministic clock.
var clock: Callable = func() -> int: return Time.get_ticks_msec()

var online := false
var _cubes := {}      # "zone:gid" -> {zone, gid, state, deadline_ms, retries_left}
var _pending := {}    # gid -> Array of {zone, action, sent_ms}, oldest first
var _abandoned := {}  # gid -> Array of {zone, at_ms}


static func _key(p_zone: int, p_gid: int) -> String:
	return "%d:%d" % [p_zone & 0xffffffff, p_gid & 0xffffffff]


func _now() -> int:
	return int(clock.call())


# ── sending, with pending-request tracking so a 5-byte reply (gid only) recovers zone and action ──
func _send(p_action: int, p_zone: int, p_gid: int) -> void:
	var queue: Array = _pending.get(p_gid, [])
	queue.append({ zone = p_zone, action = p_action, sent_ms = _now() })
	_pending[p_gid] = queue
	send_request.call(p_action, p_zone, p_gid)


func _open_requests(p_gid: int) -> Array:
	var now := _now()
	var open: Array = []
	for request: Dictionary in _pending.get(p_gid, []):
		if now - int(request.sent_ms) <= REPLY_TIMEOUT_MS:
			open.append(request)
	if open.is_empty():
		_pending.erase(p_gid)
	else:
		_pending[p_gid] = open
	return open


func _take_pending(p_gid: int) -> Dictionary:
	var open := _open_requests(p_gid)
	if open.is_empty():
		return {}
	var answered: Dictionary = open.pop_front()
	if open.is_empty():
		_pending.erase(p_gid)
	else:
		_pending[p_gid] = open
	return answered


# ── public API ──
## The caller wants a cube: send GRAB and wait for the authority.
func grab(p_zone: int, p_gid: int) -> void:
	var cube := _track(p_zone, p_gid)
	cube.state = State.GRABBING
	cube.deadline_ms = _now() + REPLY_TIMEOUT_MS
	_send(EntityPacket.OP_GRAB, p_zone, p_gid)


## The caller lets a cube go.
func release(p_zone: int, p_gid: int) -> void:
	var cube: Dictionary = _cubes.get(_key(p_zone, p_gid), {})
	match cube.get("state"):
		State.GRABBING, State.HOLDING:
			_start_release(cube)
		_:
			pass  # already releasing, orphaned, or not held


func is_holding(p_zone: int, p_gid: int) -> bool:
	return _cubes.get(_key(p_zone, p_gid), {}).get("state") == State.HOLDING


## Route a decoded 5-byte reply (outcome, gid) to its cube.
func receive_reply(p_outcome: int, p_gid: int) -> void:
	var request := _take_pending(p_gid)
	if request.is_empty():
		_late_reply(p_outcome, p_gid)
		return
	if p_outcome == EntityPacket.OUTCOME_REDIRECT:
		return  # the transport re-resolves the owner; the slice connects to one owner
	var zone: int = request.zone
	var action: int = request.action
	var cube: Dictionary = _cubes.get(_key(zone, p_gid), {})
	match cube.get("state"):
		State.GRABBING:
			if p_outcome == EntityPacket.OUTCOME_COMMITTED:
				_confirm_grab(cube)
			elif action == EntityPacket.OP_GRAB:
				_let_go(cube)
			# a RELEASE answered otherwise is older: the grab's own reply or timeout decides
		State.HOLDING:
			# a GRAB reply after the confirming COMMITTED means that COMMITTED was not the grab's
			if action == EntityPacket.OP_GRAB and p_outcome != EntityPacket.OUTCOME_COMMITTED:
				_let_go(cube)
		State.RELEASING:
			if action == EntityPacket.OP_RELEASE:
				_release_answered(cube, p_outcome)
		_:
			# the caller no longer wants this cube; a committed grab still needs releasing
			if action == EntityPacket.OP_GRAB and p_outcome == EntityPacket.OUTCOME_COMMITTED:
				_start_release(_track(zone, p_gid))


## Fire grab-reply timeouts and release retries; call once per frame.
func tick(p_now_ms: int = -1) -> void:
	var now := p_now_ms if p_now_ms >= 0 else _now()
	for key: String in _cubes.keys():
		var cube: Dictionary = _cubes.get(key, {})
		if cube.is_empty():
			continue  # forgotten earlier this tick
		var deadline: int = cube.get("deadline_ms", -1)
		if deadline < 0 or now < deadline:
			continue
		cube.deadline_ms = -1
		match cube.state:
			State.GRABBING:
				_let_go(cube)
			State.RELEASING:
				_retry_release(cube)


## The session dropped: nothing can be sent, and every hold waits for the next session to release it.
func session_lost() -> void:
	online = false
	for cube: Dictionary in _cubes.values():
		cube.deadline_ms = -1
		cube.state = State.ORPHANED


func session_up() -> void:
	online = true
	for cube: Dictionary in _cubes.values().duplicate():
		if cube.state == State.ORPHANED:
			_start_release(cube)


## The client is going away: one RELEASE per held cube, no retries.
func release_all() -> void:
	for cube: Dictionary in _cubes.values():
		send_request.call(EntityPacket.OP_RELEASE, cube.zone, cube.gid)
	_cubes.clear()


# ── internals ──
func _track(p_zone: int, p_gid: int) -> Dictionary:
	var key := _key(p_zone, p_gid)
	if not _cubes.has(key):
		_cubes[key] = { zone = p_zone, gid = p_gid, state = null, deadline_ms = -1, retries_left = 0 }
	return _cubes[key]


func _forget(p_cube: Dictionary) -> void:
	_cubes.erase(_key(p_cube.zone, p_cube.gid))


func _confirm_grab(p_cube: Dictionary) -> void:
	p_cube.deadline_ms = -1
	p_cube.state = State.HOLDING
	on_grab_confirmed.call(p_cube.zone, p_cube.gid)


## Let go of a grab whatever the reply said: release it, and remember it so a later COMMITTED is released too.
func _let_go(p_cube: Dictionary) -> void:
	_remember_abandoned(p_cube.gid, p_cube.zone)
	on_grab_lost.call(p_cube.zone, p_cube.gid)
	_start_release(p_cube)


func _remember_abandoned(p_gid: int, p_zone: int) -> void:
	var recent := _abandoned_grabs(p_gid)
	recent.append({ zone = p_zone, at_ms = _now() })
	_abandoned[p_gid] = recent


func _abandoned_grabs(p_gid: int) -> Array:
	var now := _now()
	var recent: Array = []
	for grab: Dictionary in _abandoned.get(p_gid, []):
		if now - int(grab.at_ms) <= ABANDONED_GRAB_MS:
			recent.append(grab)
	if recent.is_empty():
		_abandoned.erase(p_gid)
	else:
		_abandoned[p_gid] = recent
	return recent


func _release_answered(p_cube: Dictionary, p_outcome: int) -> void:
	match p_outcome:
		EntityPacket.OUTCOME_COMMITTED, EntityPacket.OUTCOME_DENIED:
			# committed, or not held by this player any more: nothing left to release
			var zone: int = p_cube.zone
			var gid: int = p_cube.gid
			_forget(p_cube)
			on_released.call(zone, gid)
		_:
			# CONFLICT or ERR: the hold is still there
			p_cube.deadline_ms = -1
			_retry_release(p_cube)


## A reply that outlived its request names no island: a late COMMITTED may be a grab we let go of.
func _late_reply(p_outcome: int, p_gid: int) -> void:
	if p_outcome != EntityPacket.OUTCOME_COMMITTED:
		return
	var abandoned := _abandoned_grabs(p_gid)
	_abandoned.erase(p_gid)
	for grab: Dictionary in abandoned:
		var cube := _track(grab.zone, p_gid)
		if cube.state == null:
			_start_release(cube)


func _start_release(p_cube: Dictionary) -> void:
	p_cube.deadline_ms = -1
	if not online:
		p_cube.state = State.ORPHANED
		return
	p_cube.state = State.RELEASING
	p_cube.retries_left = RELEASE_RETRIES
	_send_release(p_cube)


func _retry_release(p_cube: Dictionary) -> void:
	if int(p_cube.retries_left) == 0:
		_forget(p_cube)  # only a hold lease on the authority can free the cube now
		return
	p_cube.retries_left = int(p_cube.retries_left) - 1
	_send_release(p_cube)


func _send_release(p_cube: Dictionary) -> void:
	_send(EntityPacket.OP_RELEASE, p_cube.zone, p_cube.gid)
	p_cube.deadline_ms = _now() + RELEASE_RETRY_MS
