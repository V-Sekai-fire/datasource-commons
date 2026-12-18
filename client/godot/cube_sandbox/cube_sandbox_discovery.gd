# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## Fetches the certificate-hash discovery document with the engine's HTTP3Client (modules/http3), polled
## once a frame. On the web the engine hands the request to the browser, as hidama's page fetches it
## (net/config.mjs resolveCertHashes). The class is reached through ClassDB, as cube_sandbox_transport.gd
## reaches WebTransportPeer, so this parses on an engine without it; there the fetch fails at once and the
## client connects unpinned, as it does when discovery is unreachable.

enum State { IDLE, CONNECTING, REQUESTING, DONE, FAILED }

const ENGINE_CLASS := "HTTP3Client"
## HTTPClient-compatible values (HTTP3Client.Status matches HTTPClient.Status).
const STATUS_DISCONNECTED := 0
const STATUS_CANT_RESOLVE := 2
const STATUS_CANT_CONNECT := 4
const STATUS_CONNECTED := 5
const STATUS_REQUESTING := 6
const STATUS_BODY := 7
const STATUS_CONNECTION_ERROR := 8
const METHOD_GET := 0

var state := State.IDLE
var response_code := 0
var body := PackedByteArray()
var _client: Object
var _path := "/"


func is_supported() -> bool:
	return ClassDB.class_exists(ENGINE_CLASS)


## "https://host[:port]/path" -> [host, port, path], or [] when the URL is not https.
static func split_url(p_url: String) -> Array:
	if not p_url.begins_with("https://"):
		return []
	var rest := p_url.trim_prefix("https://")
	var slash := rest.find("/")
	var authority := rest if slash < 0 else rest.substr(0, slash)
	var path := "/" if slash < 0 else rest.substr(slash)
	var port := 443
	var colon := authority.rfind(":")
	if colon > 0 and not authority.ends_with("]"):
		var port_text := authority.substr(colon + 1)
		if not port_text.is_valid_int():
			return []
		port = int(port_text)
		authority = authority.substr(0, colon)
	if authority.is_empty():
		return []
	return [authority, port, path]


func start(p_url: String) -> Error:
	close()
	body = PackedByteArray()
	response_code = 0
	if not is_supported():
		state = State.FAILED
		return ERR_UNAVAILABLE
	return start_with(ClassDB.instantiate(ENGINE_CLASS), p_url)


## Starts the fetch on a given client with HTTP3Client's methods (the tests hand in a fake).
func start_with(p_client: Object, p_url: String) -> Error:
	close()
	body = PackedByteArray()
	response_code = 0
	var parts := split_url(p_url)
	if parts.is_empty():
		state = State.FAILED
		return ERR_INVALID_PARAMETER
	_client = p_client
	_path = parts[2]
	if int(_client.call("connect_to_host", parts[0], parts[1])) != OK:
		state = State.FAILED
		return ERR_CANT_CONNECT
	state = State.CONNECTING
	return OK


## Advances the fetch; true once it is DONE or FAILED.
func poll() -> bool:
	if _client == null or state == State.DONE or state == State.FAILED:
		return state == State.DONE or state == State.FAILED
	_client.call("poll")
	var status := int(_client.call("get_status"))
	match status:
		STATUS_CANT_RESOLVE, STATUS_CANT_CONNECT, STATUS_CONNECTION_ERROR, STATUS_DISCONNECTED:
			if state != State.REQUESTING or body.is_empty():
				state = State.FAILED
			else:
				state = State.DONE
		STATUS_CONNECTED:
			if state == State.CONNECTING:
				if int(_client.call("request", METHOD_GET, _path, PackedStringArray())) != OK:
					state = State.FAILED
				else:
					state = State.REQUESTING
			elif state == State.REQUESTING and response_code > 0:
				state = State.DONE
		STATUS_BODY:
			response_code = int(_client.call("get_response_code"))
			body.append_array(_client.call("read_response_body_chunk"))
			var length := int(_client.call("get_response_body_length"))
			if length >= 0 and body.size() >= length:
				state = State.DONE
	return state == State.DONE or state == State.FAILED


func close() -> void:
	if _client != null:
		_client.call("close")
		_client = null
	state = State.IDLE
