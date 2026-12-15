# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
extends Control
## The cube sandbox's interface, as the Babylon.js page drew it (hidama-cube-sandbox 90ca1f0^ index.html):
## the authority banner across the top, the closed "火玉 Controls" panel with the card (kicker, title, text,
## Recenter view, Reset positions, the colour scheme), the stats in the top right, and a tag over each held
## cube in its holder's colour. Sizes and fonts follow the page's tokens.

signal recenter_pressed
signal reset_pressed
signal scheme_chosen(p_scheme: String)

const Schemes := preload("cube_sandbox_schemes.gd")
const PAGE_MARGIN := 16
const COLUMN := 430
const KANJI := "火玉"

var _scheme := Schemes.DEFAULT
var _sans := _font("IBMPlexSans-Regular.woff2")
var _sans_medium := _font("IBMPlexSans-Medium.woff2")
var _mono := _font("IBMPlexMono-Regular.woff2")
var _serif := _font("Marcellus-Regular.woff2")
var _banner := PanelContainer.new()
var _banner_text := Label.new()
var _panel := VBoxContainer.new()
var _toggle := Button.new()
var _card := PanelContainer.new()
var _kicker := Label.new()
var _title := RichTextLabel.new()
var _lede := Label.new()
var _xr_message := Label.new()
var _recenter := Button.new()
var _reset := Button.new()
var _scheme_buttons := {}
var _stat := RichTextLabel.new()
var _tags := Control.new()
var _tag_nodes := {}
var _banner_kind := ""


## A font from fonts/, falling back to the 火玉 subset for the two characters the Latin faces lack.
static func _font(p_file: String) -> FontFile:
	var font: FontFile = load("res://cube_sandbox/fonts/" + p_file)
	var kanji: FontFile = load("res://cube_sandbox/fonts/NotoSansJP-hidama-subset.woff2")
	font.fallbacks = [kanji]
	return font


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tags.set_anchors_preset(Control.PRESET_FULL_RECT)
	_tags.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_tags)

	_stat.bbcode_enabled = true
	_stat.fit_content = true
	_stat.scroll_active = false
	_stat.autowrap_mode = TextServer.AUTOWRAP_OFF
	_stat.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stat.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_stat.offset_left = -560
	_stat.offset_right = -PAGE_MARGIN
	_stat.offset_top = PAGE_MARGIN
	_stat.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	add_child(_stat)

	_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_panel.position = Vector2(PAGE_MARGIN, PAGE_MARGIN)
	_panel.add_theme_constant_override("separation", 10)
	_toggle.custom_minimum_size = Vector2(44, 44)
	_toggle.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_toggle.toggle_mode = true
	_toggle.toggled.connect(_on_toggled)
	_panel.add_child(_toggle)
	_card.visible = false
	_card.custom_minimum_size.x = COLUMN
	var card_box := VBoxContainer.new()
	card_box.add_theme_constant_override("separation", 6)
	_card.add_child(card_box)
	_kicker.text = "HIDAMA · SPIKE 5020"
	card_box.add_child(_kicker)
	_title.bbcode_enabled = true
	_title.fit_content = true
	_title.scroll_active = false
	_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	card_box.add_child(_title)
	_lede.text = ("A networked-physics cube sandbox. Grab and throw the cubes — a netphys server on FoundationDB is "
			+ "the referee, so every player shares one authoritative world. There's no offline mode: if the "
			+ "server is unreachable, the scene freezes and says so.")
	_lede.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lede.custom_minimum_size.x = COLUMN - 40
	card_box.add_child(_lede)
	_xr_message.text = "Drag the cubes with your mouse."
	_xr_message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	card_box.add_child(_xr_message)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	_recenter.text = "Recenter view"
	_recenter.pressed.connect(func() -> void: recenter_pressed.emit())
	_reset.text = "Reset positions"
	_reset.pressed.connect(func() -> void: reset_pressed.emit())
	row.add_child(_recenter)
	row.add_child(_reset)
	card_box.add_child(row)
	var schemes := HBoxContainer.new()
	schemes.add_theme_constant_override("separation", 6)
	for scheme: String in Schemes.ORDER:
		var button := Button.new()
		button.text = Schemes.LABELS[scheme]
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(func() -> void: set_scheme(scheme); scheme_chosen.emit(scheme))
		_scheme_buttons[scheme] = button
		schemes.add_child(button)
	card_box.add_child(schemes)
	_panel.add_child(_card)
	add_child(_panel)

	_banner.set_anchors_preset(Control.PRESET_TOP_WIDE)
	_banner.visible = false
	_banner_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_banner.add_child(_banner_text)
	add_child(_banner)
	set_scheme(_scheme)


func _on_toggled(p_open: bool) -> void:
	_card.visible = p_open
	_toggle.text = KANJI + "  " + ("Hide" if p_open else "Controls")


## The authority banner: "" hides it, "connecting" is the accent colour, "error" is the loud one.
func set_banner(p_kind: String, p_text: String) -> void:
	_banner_kind = p_kind
	_banner.visible = not p_kind.is_empty()
	_banner_text.text = p_text
	_style_banner()
	# The banner covers the top edge, so while it shows, the panel moves to the bottom edge.
	_panel.set_anchors_preset(Control.PRESET_BOTTOM_LEFT if _banner.visible else Control.PRESET_TOP_LEFT)
	_panel.grow_vertical = Control.GROW_DIRECTION_BEGIN if _banner.visible else Control.GROW_DIRECTION_END
	_panel.position = (Vector2(PAGE_MARGIN, size.y - PAGE_MARGIN - _panel.size.y) if _banner.visible
			else Vector2(PAGE_MARGIN, PAGE_MARGIN))
	# The stats stay readable below the banner instead of under it.
	_stat.offset_top = PAGE_MARGIN + (_banner.size.y if _banner.visible else 0.0)


func banner_text() -> String:
	return _banner_text.text if _banner.visible else ""


## The stats line: islands, cubes, held, fps, then the authority line.
func set_stats(p_islands: int, p_cubes: int, p_held: int, p_fps: float, p_mode: String) -> void:
	var good: String = "#" + (Schemes.SCHEMES[_scheme].good as Color).to_html(false)
	_stat.text = ("[right]islands [color=%s]%d[/color] · cubes [color=%s]%d[/color] · held [color=%s]%d[/color] · %d fps\n%s[/right]"
			% [good, p_islands, good, p_cubes, good, p_held, roundi(p_fps), p_mode.replace("<b>", "[color=%s]" % good).replace("</b>", "[/color]")])


## Tags over held cubes: "zone:gid" -> {label, holder, screen}. Others are removed.
func set_holder_tags(p_tags: Dictionary) -> void:
	for cube_key: String in _tag_nodes.keys():
		if not p_tags.has(cube_key):
			(_tag_nodes[cube_key] as Control).queue_free()
			_tag_nodes.erase(cube_key)
	for cube_key: String in p_tags:
		var tag: Dictionary = p_tags[cube_key]
		var node: PanelContainer = _tag_nodes.get(cube_key)
		if node == null:
			node = PanelContainer.new()
			node.mouse_filter = Control.MOUSE_FILTER_IGNORE
			var label := Label.new()
			node.add_child(label)
			_tags.add_child(node)
			_tag_nodes[cube_key] = node
		var colour: Color = Schemes.HOLDER_COLORS[int(tag.holder) % Schemes.HOLDER_COLORS.size()]
		var label: Label = node.get_child(0)
		label.text = "● " + str(tag.label)
		label.add_theme_font_override("font", _mono)
		label.add_theme_font_size_override("font_size", 12)
		label.add_theme_color_override("font_color", Schemes.SCHEMES[_scheme].ink)
		node.add_theme_stylebox_override("panel", _box(Schemes.SCHEMES[_scheme].card, colour, 2, 999, Vector2(8, 2)))
		node.reset_size()
		var screen: Vector2 = tag.screen
		node.position = screen - Vector2(node.size.x / 2.0, node.size.y)


func set_scheme(p_scheme: String) -> void:
	_scheme = p_scheme
	var c: Dictionary = Schemes.SCHEMES[_scheme]
	_toggle.text = KANJI + "  " + ("Hide" if _toggle.button_pressed else "Controls")
	_style_text_button(_toggle, c.card, c.ink, c.rule, _sans, 13)
	_card.add_theme_stylebox_override("panel", _box(c.card, c.rule, 1, 10, Vector2(20, 18)))
	_kicker.add_theme_font_override("font", _mono)
	_kicker.add_theme_font_size_override("font_size", 12)
	_kicker.add_theme_color_override("font_color", c.kicker)
	_title.add_theme_font_override("normal_font", _serif)
	_title.add_theme_font_size_override("normal_font_size", 24)
	_title.text = "[color=#%s]%s[/color]  [color=#%s]Cube Sandbox[/color]" % [c.lit_hi.to_html(false), KANJI, c.heading.to_html(false)]
	for label: Label in [_lede, _xr_message]:
		label.add_theme_font_override("font", _sans)
		label.add_theme_font_size_override("font_size", 14)
		label.add_theme_color_override("font_color", c.mute)
	_style_text_button(_recenter, Color.TRANSPARENT, c.ink, c.rule, _sans_medium, 13)
	_style_text_button(_reset, Color.TRANSPARENT, c.ink, c.rule, _sans_medium, 13)
	for scheme: String in _scheme_buttons:
		var pressed := scheme == _scheme
		_style_text_button(_scheme_buttons[scheme], c.lit if pressed else Color.TRANSPARENT,
				c.button_text if pressed else c.mute, c.lit if pressed else c.rule, _mono, 11, 4, Vector2(4, 6))
	_stat.add_theme_font_override("normal_font", _mono)
	_stat.add_theme_font_size_override("normal_font_size", 11)
	_stat.add_theme_color_override("default_color", c.mute)
	_style_banner()


func _style_banner() -> void:
	var c: Dictionary = Schemes.SCHEMES[_scheme]
	var error := _banner_kind == "error"
	var background: Color = c.bad if error else c.lit
	_banner.add_theme_stylebox_override("panel", _box(background, background, 0, 0, Vector2(16, 10)))
	_banner_text.add_theme_font_override("font", _sans_medium if error else _mono)
	_banner_text.add_theme_font_size_override("font_size", 13)
	_banner_text.add_theme_color_override("font_color", Color.WHITE if error else c.button_text)


static func _box(p_fill: Color, p_border: Color, p_border_width: int, p_radius: int, p_padding: Vector2) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = p_fill
	box.border_color = p_border
	box.set_border_width_all(p_border_width)
	box.set_corner_radius_all(p_radius)
	box.content_margin_left = p_padding.x
	box.content_margin_right = p_padding.x
	box.content_margin_top = p_padding.y
	box.content_margin_bottom = p_padding.y
	return box


func _style_text_button(p_button: Button, p_fill: Color, p_text: Color, p_border: Color, p_font: Font,
		p_size: int, p_radius := 8, p_padding := Vector2(16, 10)) -> void:
	p_button.add_theme_font_override("font", p_font)
	p_button.add_theme_font_size_override("font_size", p_size)
	for state: String in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		p_button.add_theme_color_override(state, p_text)
	var normal := _box(p_fill, p_border, 1, p_radius, p_padding)
	var hover := _box(p_fill.lerp(Schemes.SCHEMES[_scheme].lit, 0.25) if p_fill.a > 0.0 else Color(Schemes.SCHEMES[_scheme].lit, 0.12), p_border, 1, p_radius, p_padding)
	for state: String in ["normal", "pressed", "focus", "disabled"]:
		p_button.add_theme_stylebox_override(state, normal)
	p_button.add_theme_stylebox_override("hover", hover)
	p_button.add_theme_stylebox_override("hover_pressed", hover)
