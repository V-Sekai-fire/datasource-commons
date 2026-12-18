# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends RefCounted
## Where the cube sandbox connects, read as hidama's page reads it (spike/5020-cube-sandbox/net/config.mjs):
## ?gw=<session url>&disc=<discovery url>&cert=<base64url sha-256>&zone=<n>. Query parameters win over the
## server host the publish writes into the page's hidama-server meta tag (on desktop, the hidama/server_host
## project setting). No host and no query: no server.

const DEFAULT_ZONE := 7777
const SESSION_PATH := "/zone"
const DISCOVERY_PATH := "/cert-hash"
const SERVER_MISSING_MESSAGE := "No server address is set. Add ?gw=<session url> and ?disc=<discovery url> to the page address."


static func _query_parameters(p_search: String) -> Dictionary:
	var parameters := {}
	for pair in p_search.trim_prefix("?").split("&", false):
		var separator := pair.find("=")
		var name := pair if separator < 0 else pair.substr(0, separator)
		var value := "" if separator < 0 else pair.substr(separator + 1)
		name = name.replace("+", " ").uri_decode()
		# URLSearchParams keeps the first of a repeated name for get().
		if not parameters.has(name):
			parameters[name] = value.replace("+", " ").uri_decode()
	return parameters


static func from_query(p_search: String, p_server_host: String) -> Dictionary:
	var parameters := _query_parameters(p_search)
	var host := p_server_host.strip_edges()
	var default_url := func(p_path: String) -> String: return "" if host.is_empty() else "https://%s%s" % [host, p_path]
	var zone_text: String = parameters.get("zone", "")
	return {
		url = parameters.get("gw", default_url.call(SESSION_PATH)),
		discovery_url = parameters.get("disc", default_url.call(DISCOVERY_PATH)),
		certificate_hash = parameters.get("cert", ""),
		zone = int(zone_text) & 0xffffffff if zone_text.is_valid_int() else DEFAULT_ZONE,
	}


## The page's query string and injected host. A desktop build has no page: the publish writes the host
## into this project setting at export.
const SERVER_HOST_SETTING := "hidama/server_host"


static func from_page() -> Dictionary:
	if not OS.has_feature("web"):
		return from_query("", str(ProjectSettings.get_setting(SERVER_HOST_SETTING, "")))
	var search: Variant = JavaScriptBridge.eval("window.location.search", true)
	var host: Variant = JavaScriptBridge.eval(
			"document.querySelector('meta[name=\"hidama-server\"]')?.content ?? ''", true)
	return from_query(search if search is String else "", host if host is String else "")


## The base64url sha-256 values in a discovery reply {"serverCertificateHashes":[{"algorithm","value"}]}.
static func certificate_hashes_from_discovery(p_text: String) -> PackedStringArray:
	var hashes := PackedStringArray()
	var parser := JSON.new()
	if parser.parse(p_text) != OK or not parser.data is Dictionary:
		return hashes
	var reply: Dictionary = parser.data
	var listed: Variant = reply.get("serverCertificateHashes", [])
	if not listed is Array:
		return hashes
	for entry: Variant in listed:
		if entry is Dictionary and entry.get("value") is String and not entry.value.is_empty():
			hashes.append(entry.value)
	return hashes
