# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## Stands in for the engine's HTTP3Client headless: the same methods and status values. A reply comes as
## the native client gives it (STATUS_BODY over several polls) or as the web one does (the whole body,
## then STATUS_CONNECTED again).

var status := 0
var connected_host := ""
var connected_port := 0
var requested_path := ""
var fail_connect := false
var web_style := false
var reply_code := 200
var reply_chunks: Array[PackedByteArray] = []
var _polls_to_connect := 2
var _length := -1


func connect_to_host(p_host: String, p_port: int = -1) -> Error:
	connected_host = p_host
	connected_port = p_port
	status = 3 # CONNECTING
	return OK


func request(_method: int, p_path: String, _headers: PackedStringArray, _body := PackedByteArray()) -> Error:
	requested_path = p_path
	status = 6 # REQUESTING
	_length = 0
	for chunk in reply_chunks:
		_length += chunk.size()
	return OK


func poll() -> Error:
	if status == 3:
		_polls_to_connect -= 1
		if _polls_to_connect <= 0:
			status = 4 if fail_connect else 5
	elif status == 6:
		status = 7 # BODY
	return OK


func get_status() -> int:
	return status


func get_response_code() -> int:
	return reply_code if status == 7 else 0


func get_response_body_length() -> int:
	return _length


func read_response_body_chunk() -> PackedByteArray:
	if status != 7:
		return PackedByteArray()
	if web_style:
		var whole := PackedByteArray()
		for chunk in reply_chunks:
			whole.append_array(chunk)
		reply_chunks.clear()
		status = 5
		return whole
	return reply_chunks.pop_front() if not reply_chunks.is_empty() else PackedByteArray()


func close() -> void:
	status = 0
