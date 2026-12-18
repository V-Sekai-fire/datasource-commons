# SPDX-License-Identifier: MIT
# Ground-truth probe: is WebTransportPeer in THIS build, and what is its API?
extends SceneTree

func _initialize() -> void:
	print("engine: ", Engine.get_version_info().get("string", "?"))
	var has := ClassDB.class_exists("WebTransportPeer")
	print("WebTransportPeer class_exists: ", has)
	if has:
		print("  can_instantiate: ", ClassDB.can_instantiate("WebTransportPeer"))
		var names := PackedStringArray()
		for m: Dictionary in ClassDB.class_get_method_list("WebTransportPeer", true):
			names.append(m.get("name", "?"))
		print("  own methods: ", names)
	for c: String in ["QUICClient", "QUICServer", "HTTP3Client", "Sandbox", "ELFScript"]:
		print(c, " class_exists: ", ClassDB.class_exists(c))
	quit(0)
