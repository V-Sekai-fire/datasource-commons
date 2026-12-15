# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## Stands in for cube_sandbox_transport.gd headless: same methods, no engine class.

enum Status { DOWN, CONNECTING, UP }

var status := Status.DOWN
var connected_url := ""
var connected_certificate_hashes := PackedStringArray()
var pending_datagrams: Array[PackedByteArray] = []
var sent_datagrams: Array[PackedByteArray] = []
## While set, a session is refused, as an unreachable server refuses it.
var refuse := false


func is_supported() -> bool:
	return true


func connect_to_url(p_url: String, p_certificate_hashes: PackedStringArray) -> Error:
	connected_url = p_url
	connected_certificate_hashes = p_certificate_hashes
	if refuse:
		status = Status.DOWN
		return ERR_CANT_CONNECT
	status = Status.UP
	return OK


func poll() -> void:
	pass


func get_status() -> Status:
	return status


func take_datagrams() -> Array[PackedByteArray]:
	var taken := pending_datagrams
	pending_datagrams = []
	return taken


func send_datagram(p_bytes: PackedByteArray) -> Error:
	sent_datagrams.append(p_bytes)
	return OK


func close() -> void:
	status = Status.DOWN
