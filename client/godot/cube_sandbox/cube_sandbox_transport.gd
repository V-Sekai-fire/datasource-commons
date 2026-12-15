# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## The one place that names the engine's WebTransport class. Every call goes through ClassDB and call(),
## so this script parses on an engine without the class, and the tests swap in a fake with the same methods.

enum Status { DOWN, CONNECTING, UP }

const ENGINE_CLASS := "WebTransportPeer"
const Discovery := preload("cube_sandbox_discovery.gd")
## MultiplayerPeer.ConnectionStatus values, which get_connection_status() is expected to return.
const ENGINE_DISCONNECTED := 0
const ENGINE_CONNECTING := 1
const ENGINE_CONNECTED := 2

var _peer: Object


func is_supported() -> bool:
	var method := "connect_to_url" if OS.has_feature("web") else "create_client"
	return ClassDB.class_exists(ENGINE_CLASS) and ClassDB.class_has_method(ENGINE_CLASS, method)


func connect_to_url(p_url: String, p_certificate_hashes: PackedStringArray) -> Error:
	close()
	if not is_supported():
		return ERR_UNAVAILABLE
	_peer = ClassDB.instantiate(ENGINE_CLASS)
	if OS.has_feature("web"):
		return _peer.call("connect_to_url", p_url, p_certificate_hashes)
	# Natively the engine's client is picoquic, opened with create_client(host, port, path): connect_to_url
	# and the datagram reads below are the browser's backend only, and return nothing on desktop.
	var parts := Discovery.split_url(p_url)
	if parts.is_empty():
		return ERR_INVALID_PARAMETER
	# Connect by address: netphysd's QUIC listener does not complete a handshake whose TLS server name
	# is the public host name (the handshake to cube-sandbox.fly.dev:443 never finishes; to its address it
	# does), so the client resolves the host and sends no name.
	var host: String = parts[0]
	if not host.is_valid_ip_address():
		host = IP.resolve_hostname(host, IP.TYPE_IPV4)
		if host.is_empty():
			return ERR_CANT_RESOLVE
	return _peer.call("create_client", host, parts[1], parts[2])


func poll() -> void:
	if _peer != null and _peer.has_method("poll"):
		_peer.call("poll")


func get_status() -> Status:
	if _peer == null:
		return Status.DOWN
	match int(_peer.call("get_connection_status")):
		ENGINE_CONNECTING:
			return Status.CONNECTING
		ENGINE_CONNECTED:
			return Status.UP
	return Status.DOWN


func take_datagrams() -> Array[PackedByteArray]:
	var taken: Array[PackedByteArray] = []
	if _peer == null:
		return taken
	if OS.has_feature("web"):
		while int(_peer.call("get_available_datagram_count")) > 0:
			taken.append(_peer.call("get_datagram"))
		return taken
	# Natively, received datagrams queue as MultiplayerPeer packets.
	while int(_peer.call("get_available_packet_count")) > 0:
		taken.append(_peer.call("get_packet"))
	return taken


func send_datagram(p_bytes: PackedByteArray) -> Error:
	if _peer == null:
		return ERR_UNCONFIGURED
	return _peer.call("send_datagram", p_bytes)


func close() -> void:
	if _peer != null and _peer.has_method("close"):
		_peer.call("close")
	_peer = null
