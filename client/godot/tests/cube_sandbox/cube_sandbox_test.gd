# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends SceneTree
## Run, in godot/: godot --headless --path . --script res://tests/cube_sandbox/cube_sandbox_test.gd -- --golden=DIR
## DIR holds packet_golden_full.csv, prop_payload_golden.csv and heartbeat_golden.csv from
## V-Sekai-fire/contract-entity-packet; the workflow fetches them at a pinned commit.

const PACKET_PATH := "res://cube_sandbox/entity_packet.gd"
const CONFIG_PATH := "res://cube_sandbox/cube_sandbox_config.gd"
const SCENE_PATH := "res://cube_sandbox/cube_sandbox.tscn"
const FakeTransport := preload("fake_transport.gd")
const CUBE_COUNT := 16
const ZONE := 7777
const FRAMES_MAX := 120
## The size the page plays at in the itch.io frame.
const HOLD_VIEWPORT_SIZE := Vector2i(1280, 720)

var _problems := PackedStringArray()
var _checks := 0
var _logger := ScriptErrorLogger.new()


## A script error inside the scene fails the run even when the cubes still come out right.
class ScriptErrorLogger extends Logger:
	var errors := PackedStringArray()
	var _mutex := Mutex.new()

	func _log_error(_function: String, p_file: String, p_line: int, p_code: String, p_rationale: String,
			_editor_notify: bool, p_error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if p_error_type != ERROR_TYPE_SCRIPT:
			return
		_mutex.lock()
		errors.append("script error %s %s (%s:%d)" % [p_code, p_rationale, p_file, p_line])
		_mutex.unlock()

	func _log_message(_message: String, _error: bool) -> void:
		pass


func _initialize() -> void:
	var golden := _argument("--golden=", "")
	if golden.is_empty():
		_finish("--golden=DIR is required")
		return
	# load(), not preload(): a missing script must fail this run by name, not at parse time.
	var packet: Script = _load(PACKET_PATH)
	var config: Script = _load(CONFIG_PATH)
	var scene: PackedScene = _load(SCENE_PATH)
	if packet == null or config == null or scene == null:
		_finish("")
		return
	_check_packet_golden(packet, golden.path_join("packet_golden_full.csv"))
	_check_prop_payload_golden(packet, golden.path_join("prop_payload_golden.csv"))
	_check_heartbeat_golden(packet, golden.path_join("heartbeat_golden.csv"))
	_check_frame(packet)
	_check_config(config)
	_check_project()
	await _check_scene_draws_cubes(packet, scene)
	await _check_scene_holds_a_cube(packet, scene)
	await _check_interface(packet, scene)
	_check_discovery()
	await _check_scene_discovers_over_http3(scene)
	_finish("")


func _load(p_path: String) -> Resource:
	if not ResourceLoader.exists(p_path):
		_problems.append("%s is missing" % p_path)
		return null
	return load(p_path)


func _expect(p_condition: bool, p_what: String) -> void:
	_checks += 1
	if not p_condition:
		_problems.append(p_what)


func _rows(p_path: String) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	var file := FileAccess.open(p_path, FileAccess.READ)
	if file == null:
		_problems.append("cannot read %s" % p_path)
		return rows
	var header := file.get_csv_line()
	while not file.eof_reached():
		var cells := file.get_csv_line()
		if cells.size() != header.size():
			continue
		var row := {}
		for index in header.size():
			row[header[index]] = cells[index]
		rows.append(row)
	if rows.is_empty():
		_problems.append("%s has no rows" % p_path)
	return rows


func _check_packet_golden(p_packet: Script, p_path: String) -> void:
	for row in _rows(p_path):
		var bytes: PackedByteArray = row.hex.hex_decode()
		var decoded: Dictionary = p_packet.decode(bytes)
		var label: String = "packet gid %s" % row.gid
		_expect(decoded.gid == int(row.gid), label + ": gid")
		var axes := ["pumx", "pumy", "pumz"]
		for axis in 3:
			_expect(decoded.position_micrometres[axis] == int(row[axes[axis]]), label + ": position " + axes[axis])
		var velocity := ["velx", "vely", "velz"]
		var acceleration := ["accx", "accy", "accz"]
		for axis in 3:
			_expect(decoded.velocity_codes[axis] == int(row[velocity[axis]]), label + ": " + velocity[axis])
			_expect(decoded.acceleration_codes[axis] == int(row[acceleration[axis]]), label + ": " + acceleration[axis])
		_expect(p_packet.unsigned_decimal(decoded.hlc) == row.hlc, label + ": hlc")
		_expect(decoded.class_owner == int(row.class_owner), label + ": class_owner")
		_expect(decoded.sub_index == int(row.sub_index), label + ": sub_index")
		var rotation := ["swing_x", "swing_z", "twist"]
		for axis in 3:
			_expect(decoded.rotation_codes[axis] == int(row[rotation[axis]]), label + ": " + rotation[axis])
		_expect((decoded.payload as PackedByteArray).hex_encode() == row.payload, label + ": payload")
		_expect(p_packet.encode(decoded) == bytes, label + ": encode(decode(hex)) is not hex")
		var metres: Vector3 = p_packet.position_metres(decoded.position_micrometres)
		_expect(is_equal_approx(metres.x, int(row.pumx) / 1000000.0), label + ": metres x")


func _check_prop_payload_golden(p_packet: Script, p_path: String) -> void:
	for row in _rows(p_path):
		var prop: Dictionary = p_packet.decode_prop_payload(row.hex.hex_decode())
		var label: String = "prop payload tick %s" % row.tick
		_expect(not prop.is_empty(), label + ": not read as a prop")
		if prop.is_empty():
			continue
		var columns := ["ang_vel_x", "ang_vel_y", "ang_vel_z"]
		for axis in 3:
			_expect(prop.angular_velocity_codes[axis] == int(row[columns[axis]]), label + ": " + columns[axis])
		_expect(p_packet.unsigned_decimal(prop.tick) == row.tick, label + ": tick")
		var heartbeat: Dictionary = p_packet.decode_island_heartbeat(row.hex.hex_decode())
		_expect(heartbeat.is_empty(), label + ": a prop read as a heartbeat")


func _check_heartbeat_golden(p_packet: Script, p_path: String) -> void:
	for row in _rows(p_path):
		var bytes: PackedByteArray = row.hex.hex_decode()
		var heartbeat: Dictionary = p_packet.decode_island_heartbeat(bytes)
		var label: String = "heartbeat zone %s" % row.zone
		_expect(not heartbeat.is_empty(), label + ": not read as a heartbeat")
		if heartbeat.is_empty():
			continue
		_expect(heartbeat.zone == int(row.zone), label + ": zone")
		for field in ["owner", "epoch", "tick", "durable_tick"]:
			_expect(p_packet.unsigned_decimal(heartbeat[field]) == row[field], label + ": " + field)
		_expect(p_packet.decode_prop_payload(bytes).is_empty(), label + ": a heartbeat read as a prop")


# The frame is Godot's own: no handedness flip, so a quarter twist turns +X to -Z.
func _check_frame(p_packet: Script) -> void:
	_expect(p_packet.rotation_basis([0, 0, 0]).is_equal_approx(Basis.IDENTITY), "rotation: zero codes are not identity")
	var quarter_twist: Basis = p_packet.rotation_basis([0, 0, 16384])
	_expect(quarter_twist.x.is_equal_approx(Vector3(0, 0, -1)), "rotation: a quarter twist does not turn +X to -Z")
	var position: Vector3 = p_packet.position_metres([1000000, -2500000, -3000000])
	_expect(position.is_equal_approx(Vector3(1, -2.5, -3)), "position: micrometres to metres flips or scales")


func _check_config(p_config: Script) -> void:
	var given: Dictionary = p_config.from_query("?gw=https%3A%2F%2Flab.test%3A4433%2Fzone&disc=https://lab.test:8443/cert-hash&zone=12", "")
	_expect(given.url == "https://lab.test:4433/zone", "config: ?gw= not read")
	_expect(given.discovery_url == "https://lab.test:8443/cert-hash", "config: ?disc= not read")
	_expect(given.zone == 12, "config: ?zone= not read")
	var injected: Dictionary = p_config.from_query("", "host.test")
	_expect(injected.url == "https://host.test/zone", "config: injected host has no /zone url")
	_expect(injected.discovery_url == "https://host.test/cert-hash", "config: injected host has no /cert-hash url")
	_expect(injected.zone == ZONE, "config: default zone")
	var nothing: Dictionary = p_config.from_query("", "")
	_expect(nothing.url.is_empty() and nothing.discovery_url.is_empty(), "config: a server with no host and no query")
	var hashes: PackedStringArray = p_config.certificate_hashes_from_discovery(
			'{"serverCertificateHashes":[{"algorithm":"sha-256","value":"q83vEjRWeJA"},{"algorithm":"sha-256"}]}')
	_expect(hashes == PackedStringArray(["q83vEjRWeJA"]), "config: discovery hashes %s" % hashes)
	_expect(p_config.certificate_hashes_from_discovery("not json").is_empty(), "config: bad discovery json")
	# A desktop build has no page: the publish writes the host into this project setting at export.
	ProjectSettings.set_setting("hidama/server_host", "desk.test")
	var desktop: Dictionary = p_config.from_page()
	_expect(desktop.url == "https://desk.test/zone", "config: desktop host setting not read, url %s" % desktop.url)
	_expect(desktop.discovery_url == "https://desk.test/cert-hash", "config: desktop host has no /cert-hash url")
	ProjectSettings.set_setting("hidama/server_host", "")
	_expect(p_config.from_page().url.is_empty(), "config: a desktop build with no host setting has a server")


# The project opens the cube sandbox, with no autoload of another client.
func _check_project() -> void:
	var project := ConfigFile.new()
	_expect(project.load("res://project.godot") == OK, "project.godot does not load")
	_expect(project.get_value("application", "run/main_scene", "") == SCENE_PATH, "the main scene is not the cube sandbox")
	_expect(not project.has_section("autoload"), "project.godot has autoloads")
	_expect(project.get_value("application", "boot_splash/show_image", true) == false, "the export shows the Godot boot splash")


func _state_frame(p_packet: Script, p_gid: int) -> PackedByteArray:
	return p_packet.encode({
		gid = p_gid,
		position_micrometres = [p_gid * 100000, 90000, -p_gid * 50000],
		velocity_codes = [0, 0, 0],
		acceleration_codes = [0, 0, 0],
		hlc = p_gid,
		class_owner = 4 << 24,
		sub_index = ZONE,
		rotation_codes = [0, 0, 0],
		payload = PackedByteArray(),
	})


func _check_scene_draws_cubes(p_packet: Script, p_scene: PackedScene) -> void:
	OS.add_logger(_logger)
	var sandbox := p_scene.instantiate()
	sandbox.set("autostart", false)
	var transport := FakeTransport.new()
	root.add_child(sandbox)
	sandbox.call("start_with_transport", transport, "https://lab.test/zone", PackedStringArray())
	for gid in range(1, CUBE_COUNT + 1):
		transport.pending_datagrams.append(_state_frame(p_packet, gid))
	# Noise the router must drop: gid 0, a reply-sized datagram, an odd size, an unlisted class.
	var no_cube := _state_frame(p_packet, 0)
	transport.pending_datagrams.append(no_cube)
	transport.pending_datagrams.append(PackedByteArray([0, 0, 0, 0, 1]))
	transport.pending_datagrams.append(PackedByteArray([1, 2, 3]))
	var unlisted := _state_frame(p_packet, 99)
	unlisted.encode_u32(48, 9 << 24)
	transport.pending_datagrams.append(unlisted)
	for _frame in FRAMES_MAX:
		await process_frame
		if transport.pending_datagrams.is_empty():
			break
	await process_frame
	var cubes: Dictionary = sandbox.call("cube_nodes")
	_expect(cubes.size() == CUBE_COUNT, "scene: %d cubes drawn, wanted %d" % [cubes.size(), CUBE_COUNT])
	var third: Node3D = cubes.get("%d:3" % ZONE)
	_expect(third != null and third.position.is_equal_approx(Vector3(0.3, 0.09, -0.15)), "scene: cube 3 is not at its pose")
	sandbox.queue_free()
	OS.remove_logger(_logger)
	_problems.append_array(_logger.errors)


## Real mouse events into the scene, the fake transport for the wire (hidama-netphysd#94: a grab moves nothing).
func _check_scene_holds_a_cube(p_packet: Script, p_scene: PackedScene) -> void:
	OS.add_logger(_logger)
	var sandbox := p_scene.instantiate()
	sandbox.set("autostart", false)
	var transport := FakeTransport.new()
	# The page's size in the itch.io frame. A real window is sized to it and shows the run; the headless
	# root window is 64 px whatever is asked, so there the scene runs in a viewport of its own.
	var viewport: Node = root
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_size(HOLD_VIEWPORT_SIZE)
		await process_frame
	if Vector2i(root.get_visible_rect().size) != HOLD_VIEWPORT_SIZE:
		viewport = SubViewport.new()
		viewport.size = HOLD_VIEWPORT_SIZE
		root.add_child(viewport)
	viewport.add_child(sandbox)
	sandbox.call("start_with_transport", transport, "https://lab.test/zone", PackedStringArray())
	for gid in range(1, CUBE_COUNT + 1):
		transport.pending_datagrams.append(_state_frame(p_packet, gid))
	for _frame in 4:
		await process_frame
	var camera: Camera3D = sandbox.get_node("Camera")
	var cube_position := Vector3(0.3, 0.09, -0.15) # cube 3's pose in _state_frame
	var screen := camera.unproject_position(cube_position)
	var player: int = sandbox.get("player")
	var sent_before := transport.sent_datagrams.size()
	await _watch()
	_mouse(sandbox, screen, true)
	await process_frame
	var grab := _sent_after(transport, sent_before)
	# The page's encodeRequest: action u8, then zone, gid and player as big-endian u32.
	var expected := PackedByteArray([0])
	for word: int in [ZONE, 3, player]:
		expected.append_array(PackedByteArray([(word >> 24) & 0xff, (word >> 16) & 0xff, (word >> 8) & 0xff, word & 0xff]))
	_expect(grab.size() == 1 and grab[0] == expected, "hold: a press on cube 3 sends one GRAB for it, as the page encodes it")
	# COMMITTED for gid 3, then hold still: every push is at the cube, to 1 µm.
	transport.pending_datagrams.append(PackedByteArray([0, 0, 0, 0, 3]))
	sent_before = transport.sent_datagrams.size()
	await create_timer(0.1).timeout
	var pushes := _pushes(p_packet, _sent_after(transport, sent_before))
	_expect(pushes.size() >= 3, "hold: pushes every tick while held (%d in 0.1 s)" % pushes.size())
	var worst := 0.0
	for push: Dictionary in pushes:
		worst = maxf(worst, (p_packet.position_metres(push.position_micrometres) - cube_position).length())
		_expect(p_packet.owner_of(push.class_owner) == player and push.sub_index == ZONE and push.gid == 3,
				"hold: a push is a prop of this player, in the cube's island")
	_expect(worst <= 1e-6, "hold: a grab moves the cube %.1f µm, wanted at most 1" % (worst * 1e6))
	# Planted control: the page's old fixed plane at y = 1.2 m puts the hand far from the cube.
	var origin := camera.project_ray_origin(screen + Vector2(0, -1))
	var direction := camera.project_ray_normal(screen + Vector2(0, -1))
	var fixed_plane_hand: Variant = Plane(Vector3.UP, 1.2).intersects_ray(origin, direction)
	_expect(fixed_plane_hand == null or ((fixed_plane_hand as Vector3) - cube_position).length() > 1e-6, "hold: planted control, the fixed plane fails the 1 µm check")
	# One pixel up lifts the cube by about a pixel's width at the cube, never toward the horizon.
	await _watch()
	_motion(sandbox, screen + Vector2(0, -1))
	sent_before = transport.sent_datagrams.size()
	await create_timer(0.05).timeout
	pushes = _pushes(p_packet, _sent_after(transport, sent_before))
	var moved: Vector3 = Vector3.ZERO if pushes.is_empty() else p_packet.position_metres(pushes[-1].position_micrometres) - cube_position
	# A pixel's width at the cube, for this viewport (about 5.5 mm at 1280x720).
	var pixel := 2.0 * camera.global_position.distance_to(cube_position) * tan(deg_to_rad(camera.fov) / 2.0) \
			/ sandbox.get_viewport().get_visible_rect().size.y
	_expect(sandbox.get_viewport().get_visible_rect().size == Vector2(HOLD_VIEWPORT_SIZE), "hold: the scene runs at 1280x720")
	_expect(moved.y > 0.0 and moved.length() < 1.5 * pixel,
			"hold: one pixel up lifts the cube %.3f mm, wanted up and under 1.5 pixels (%.2f mm)" % [moved.length() * 1000.0, 1.5 * pixel * 1000.0])
	# Let go: the last pose, then RELEASE.
	sent_before = transport.sent_datagrams.size()
	await _watch()
	_mouse(sandbox, screen + Vector2(0, -1), false)
	await process_frame
	var tail := _sent_after(transport, sent_before)
	_expect(tail.size() >= 2 and tail[-2].size() == p_packet.SIZE and tail[-1].size() == 13 and tail[-1][0] == 3 and tail[-1][8] == 3,
			"hold: a release sends the last pose, then RELEASE for cube 3")
	_expect(sandbox.get("held") == null, "hold: a release lets go on screen")
	# A grab the authority denies goes back to the feed, and sends no push.
	_mouse(sandbox, screen, true)
	await process_frame
	transport.pending_datagrams.append(PackedByteArray([1, 0, 0, 0, 3]))
	sent_before = transport.sent_datagrams.size()
	await create_timer(0.05).timeout
	_expect(sandbox.get("held") == null, "hold: a DENIED grab lets go")
	_expect(_pushes(p_packet, _sent_after(transport, sent_before)).is_empty(), "hold: a DENIED grab pushes nothing")
	_mouse(sandbox, screen, false)
	(sandbox if viewport == root else viewport).queue_free()
	OS.remove_logger(_logger)
	_problems.append_array(_logger.errors)


const DISCOVERY_PATH := "res://cube_sandbox/cube_sandbox_discovery.gd"
const FakeHTTP3Client := preload("fake_http3_client.gd")
const DISCOVERY_REPLY := '{"serverCertificateHashes":[{"algorithm":"sha-256","value":"wkvVgDq63s81gDhFIif-AmaFaWMYGWSFxo4sY2YlqU4"}]}'


## The discovery fetch over HTTP3Client: URL split, a reply native-style (several chunks) and web-style
## (the whole body, then connected again), and a client that cannot connect.
## The interface the Babylon page had: the banner, the stats, the colour scheme, Reset positions, and the
## holder tag on a held cube.
func _check_interface(p_packet: Script, p_scene: PackedScene) -> void:
	OS.add_logger(_logger)
	var sandbox := p_scene.instantiate()
	sandbox.set("autostart", false)
	var transport := FakeTransport.new()
	transport.refuse = true
	# The page's size: in the headless 64 px root the panel's 44 px toggle would cover the cubes.
	var viewport := SubViewport.new()
	viewport.size = HOLD_VIEWPORT_SIZE
	root.add_child(viewport)
	viewport.add_child(sandbox)
	var hud: Control = sandbox.get_node("Interface/Hud")
	sandbox.call("start_with_transport", transport, "https://lab.test/zone", PackedStringArray())
	await process_frame
	await process_frame
	_expect(String(hud.call("banner_text")).begins_with("Server unreachable"),
			"interface: a refused session shows the unreachable banner, not %s" % hud.call("banner_text"))
	transport.refuse = false
	for _frame in 120:
		await process_frame
		if transport.status == FakeTransport.Status.UP:
			break
	for gid in range(1, CUBE_COUNT + 1):
		transport.pending_datagrams.append(_state_frame(p_packet, gid))
	for _frame in 30:
		await process_frame
	await create_timer(0.3).timeout
	_expect(String(hud.call("banner_text")).is_empty(), "interface: the banner hides once the session is up")
	var stats: String = hud.get("_stat").get_parsed_text()
	_expect(stats.contains("cubes %d" % CUBE_COUNT) and stats.contains("authority online"),
			"interface: the stats say %s" % stats.replace("\n", " / "))

	var Schemes: Script = load("res://cube_sandbox/cube_sandbox_schemes.gd")
	sandbox.call("apply_scheme", "blueprint")
	var environment: Environment = sandbox.get_node("Environment").environment
	_expect(environment.background_color == Schemes.SCHEMES.blueprint.paper, "interface: Blueprint paints the background")
	sandbox.call("apply_scheme", "observatory")

	var sent_before: int = transport.sent_datagrams.size()
	_expect(sandbox.call("reset_positions"), "interface: Reset positions goes out while the session is up")
	var resets := _sent_after(transport, sent_before)
	_expect(resets.size() == 1 and resets[0].size() == 13 and resets[0][0] == 4,
			"interface: Reset positions sends one RESET (op 4) for the one island drawn")

	var player: int = sandbox.get("player")
	var camera: Camera3D = sandbox.get_node("Camera")
	_mouse(sandbox, camera.unproject_position(Vector3(0.3, 0.09, -0.15)), true)
	await process_frame
	transport.pending_datagrams.append(PackedByteArray([0, 0, 0, 0, 3]))
	for _frame in 5:
		await process_frame
	var tags: Dictionary = hud.get("_tag_nodes")
	var tag: Control = tags.get("%d:3" % ZONE)
	_expect(tag != null and (tag.get_child(0) as Label).text == "● you", "interface: the held cube carries a \"you\" tag")
	_mouse(sandbox, camera.unproject_position(Vector3(0.3, 0.09, -0.15)), false)
	viewport.queue_free()
	OS.remove_logger(_logger)
	_problems.append_array(_logger.errors)


func _check_discovery() -> void:
	var discovery_script: Script = _load(DISCOVERY_PATH)
	if discovery_script == null:
		return
	_expect(discovery_script.split_url("https://cube-sandbox.fly.dev/cert-hash") == ["cube-sandbox.fly.dev", 443, "/cert-hash"], "discovery: url split")
	_expect(discovery_script.split_url("https://10.88.0.8:7544/cert-hash") == ["10.88.0.8", 7544, "/cert-hash"], "discovery: url with a port")
	_expect(discovery_script.split_url("http://plain.example/cert-hash").is_empty(), "discovery: planted, a non-https url is refused")
	for web_style in [false, true]:
		var client := FakeHTTP3Client.new()
		client.web_style = web_style
		var reply := DISCOVERY_REPLY.to_utf8_buffer()
		client.reply_chunks = [reply.slice(0, 20), reply.slice(20)]
		var discovery: RefCounted = discovery_script.new()
		_expect(discovery.start_with(client, "https://zone.example.org:7544/cert-hash") == OK, "discovery: starts")
		var polls := 0
		while not discovery.poll() and polls < 20:
			polls += 1
		var label := "discovery (%s)" % ("web" if web_style else "native")
		_expect(client.connected_host == "zone.example.org" and client.connected_port == 7544 and client.requested_path == "/cert-hash",
				label + ": connects to the host and GETs the path")
		_expect(discovery.state == discovery_script.State.DONE and discovery.response_code == 200, label + ": done with 200")
		_expect(discovery.body.get_string_from_utf8() == DISCOVERY_REPLY, label + ": the whole body, both chunks")
	var refused := FakeHTTP3Client.new()
	refused.fail_connect = true
	var failed: RefCounted = discovery_script.new()
	failed.start_with(refused, "https://zone.example.org/cert-hash")
	var polls := 0
	while not failed.poll() and polls < 20:
		polls += 1
	_expect(failed.state == discovery_script.State.FAILED, "discovery: a client that cannot connect fails")


## The scene asks discovery over HTTP/3 and pins the session to the hash it returns; a discovery that
## never answers lets the session go unpinned after the timeout, as the page does.
func _check_scene_discovers_over_http3(p_scene: PackedScene) -> void:
	var discovery_script: Script = _load(DISCOVERY_PATH)
	if discovery_script == null:
		return
	OS.add_logger(_logger)
	for answers in [true, false]:
		var sandbox := p_scene.instantiate()
		sandbox.set("autostart", false)
		root.add_child(sandbox)
		var transport := FakeTransport.new()
		var client := FakeHTTP3Client.new()
		client.reply_chunks = [DISCOVERY_REPLY.to_utf8_buffer()]
		if not answers:
			client.set("_polls_to_connect", 1000000) # never connects
		sandbox.set("transport", transport)
		sandbox.set("configuration", {url = "https://zone.example.org/zone", discovery_url = "https://zone.example.org/cert-hash", certificate_hash = "", zone = ZONE})
		# The scene starts the fetch itself; hand it a discovery whose start() uses the fake client.
		var hooked := HookedDiscovery.new()
		hooked.client = client
		sandbox.set("discovery", hooked)
		sandbox.call("_begin_attempt")
		var waited := 0.0
		while transport.connected_url.is_empty() and waited < 4.0:
			await create_timer(0.05).timeout
			waited += 0.05
		if answers:
			_expect(transport.connected_certificate_hashes == PackedStringArray(["wkvVgDq63s81gDhFIif-AmaFaWMYGWSFxo4sY2YlqU4"]),
					"scene: the session is pinned to the hash discovery gave over HTTP/3")
		else:
			_expect(transport.connected_url == "https://zone.example.org/zone" and transport.connected_certificate_hashes.is_empty(),
					"scene: a discovery that never answers lets the session go unpinned after the timeout")
		sandbox.queue_free()
	OS.remove_logger(_logger)
	_problems.append_array(_logger.errors)


class HookedDiscovery:
	extends "res://cube_sandbox/cube_sandbox_discovery.gd"
	var client: Object

	func start(p_url: String) -> Error:
		return start_with(client, p_url)


## --watch=SECONDS holds each step of the hold test on screen that long.
func _watch() -> void:
	var seconds := float(_argument("--watch=", "0"))
	if seconds > 0.0:
		await create_timer(seconds).timeout


func _mouse(p_sandbox: Node, p_position: Vector2, p_pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = p_pressed
	event.position = p_position
	p_sandbox.get_viewport().push_input(event)


func _motion(p_sandbox: Node, p_position: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	event.position = p_position
	p_sandbox.get_viewport().push_input(event)


func _sent_after(p_transport: RefCounted, p_count: int) -> Array[PackedByteArray]:
	var sent: Array[PackedByteArray] = p_transport.sent_datagrams
	return sent.slice(p_count)


func _pushes(p_packet: Script, p_datagrams: Array[PackedByteArray]) -> Array[Dictionary]:
	var pushes: Array[Dictionary] = []
	for datagram in p_datagrams:
		if datagram.size() == p_packet.SIZE:
			pushes.append(p_packet.decode(datagram))
	return pushes


func _argument(p_prefix: String, p_default: String) -> String:
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with(p_prefix):
			return argument.trim_prefix(p_prefix)
	return p_default


func _finish(p_usage: String) -> void:
	if not p_usage.is_empty():
		_problems.append(p_usage)
	for problem in _problems:
		push_error(problem)
	print("cube sandbox: %d checks, %d problems" % [_checks, _problems.size()])
	quit(0 if _problems.is_empty() else 1)
