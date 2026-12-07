class_name LayersUI
extends CanvasLayer
## Prototype UI: an information panel on the left and a Photoshop-style layers
## panel on the right. It knows nothing about ADCP or CTD; it drives every node in
## the "data_layers" group (see DataLayer) through that class's API only.

const PANEL_BG := Color(0.16, 0.16, 0.17, 0.94)
const ROW_SELECTED := Color(1, 1, 1, 0.14)
const TEXT_DIM := Color(1, 1, 1, 0.55)
const INFO_WIDTH := 290.0
const LAYERS_WIDTH := 270.0

var _layers: Array[DataLayer] = []
var _layer_box: VBoxContainer
var _scroll: ScrollContainer
var _expanded := {}  # DataLayer -> bool
var _info_shown := {}  # DataLayer -> bool, whether its info text is open
var _info_labels := {}  # DataLayer -> Label under the group row
var _item_eyes := {}  # "instance_id:item_id" -> IconButton
var _bars := {}  # DataLayer -> {option, texture, lo, hi} for the colour bar section
var _info_box: VBoxContainer
var _selected_layer: DataLayer
var _selected_item := -2
var _row_panels := {}  # "instance_id:item_id" -> PanelContainer, for the highlight

var _info_root: HBoxContainer
var _info_panel: PanelContainer
var _info_tab: IconButton
var _info_open := true
var _info_title: Label
var _info_hint: Label
var _info_grid: GridContainer
var _info_values := {}  # field name -> Label


## Small white vector icons, so nothing depends on font glyphs.
class IconButton extends Button:
	enum Kind { EYE, MENU, PIN, INFO, CHEVRON_LEFT, CHEVRON_RIGHT }

	var kind := Kind.EYE
	var active := true:
		set(value):
			active = value
			queue_redraw()

	func _init(icon_kind: Kind, icon_size := Vector2(28, 28)) -> void:
		kind = icon_kind
		flat = true
		focus_mode = Control.FOCUS_NONE
		custom_minimum_size = icon_size

	func _draw() -> void:
		var c := size * 0.5
		var col := Color(1, 1, 1, 1.0 if active else 0.35)
		if is_hovered() and not active:
			col = Color(1, 1, 1, 0.6)
		match kind:
			Kind.EYE:
				var upper := PackedVector2Array()
				var lower := PackedVector2Array()
				for i in 17:
					var u := i / 16.0
					var x := (u - 0.5) * 18.0
					var h := 5.5 * (1.0 - pow(2.0 * u - 1.0, 2.0))
					upper.append(c + Vector2(x, -h))
					lower.append(c + Vector2(x, h))
				lower.reverse()
				upper.append_array(lower)
				draw_polyline(upper, col, 1.6, true)
				draw_circle(c, 3.0, col)
				if not active:
					draw_line(c + Vector2(-8, 7), c + Vector2(8, -7), col, 1.6, true)
			Kind.MENU:
				for dy in [-5.0, 0.0, 5.0]:
					draw_line(c + Vector2(-7, dy), c + Vector2(7, dy), col, 1.8)
			Kind.PIN:
				draw_circle(c + Vector2(0, -3), 5.0, col)
				draw_colored_polygon(PackedVector2Array([c + Vector2(-4.2, -0.5), c + Vector2(4.2, -0.5), c + Vector2(0, 8.5)]), col)
				draw_circle(c + Vector2(0, -3), 1.8, Color(0.16, 0.16, 0.17))
			Kind.INFO:
				draw_arc(c, 8.0, 0.0, TAU, 24, col, 1.6, true)
				draw_circle(c + Vector2(0, -3.5), 1.2, col)
				draw_line(c + Vector2(0, -0.5), c + Vector2(0, 4.5), col, 1.8)
			Kind.CHEVRON_LEFT, Kind.CHEVRON_RIGHT:
				var d := -1.0 if kind == Kind.CHEVRON_LEFT else 1.0
				draw_polyline(PackedVector2Array([c + Vector2(-3 * d, -6), c + Vector2(3 * d, 0), c + Vector2(-3 * d, 6)]), col, 2.0, true)


func _ready() -> void:
	_build_info_panel()
	_build_layers_panel()
	for node in get_tree().get_nodes_in_group("data_layers"):
		var layer := node as DataLayer
		if layer == null:
			continue
		_layers.append(layer)
		layer.items_changed.connect(_rebuild_layers)
		layer.item_state_changed.connect(_on_item_state_changed.bind(layer))
		layer.info_changed.connect(_refresh_info_text.bind(layer))
		layer.legend_changed.connect(_update_bar.bind(layer))
		layer.selection_changed.connect(_on_selection_changed)
		_add_bar(layer)
	_rebuild_layers()
	_show_metadata({})


func _style(radius := 6, margin := 10) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = PANEL_BG
	style.set_corner_radius_all(radius)
	style.set_content_margin_all(margin)
	return style


func _label(text := "", size := 14, color := Color.WHITE) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	return label


# --- Layers panel (right) ---

func _build_layers_panel() -> void:
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	panel.offset_top = 16
	panel.offset_right = -16
	panel.custom_minimum_size.x = LAYERS_WIDTH
	panel.add_theme_stylebox_override("panel", _style())
	add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	panel.add_child(box)
	box.add_child(_label("Layers", 16))
	box.add_child(HSeparator.new())
	_layer_box = VBoxContainer.new()
	_layer_box.add_theme_constant_override("separation", 4)
	_layer_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.add_child(_layer_box)
	box.add_child(_scroll)
	get_viewport().size_changed.connect(_fit_scroll)


## Let the layer list grow with its content, then scroll once it would leave the window.
func _fit_scroll() -> void:
	_scroll.custom_minimum_size.y = minf(_layer_box.get_combined_minimum_size().y, get_viewport().get_visible_rect().size.y - 120.0)


func _rebuild_layers() -> void:
	for child in _layer_box.get_children():
		child.queue_free()
	_row_panels.clear()
	_item_eyes.clear()
	_info_labels.clear()
	for layer in _layers:
		_add_group(layer)
	_highlight_selection()
	_fit_scroll.call_deferred()


func _add_group(layer: DataLayer) -> void:
	var group := VBoxContainer.new()
	group.add_theme_constant_override("separation", 2)
	_layer_box.add_child(group)

	var items := layer.get_items()
	var header := _row(layer, -1)
	var eye := IconButton.new(IconButton.Kind.EYE)
	eye.active = layer.layer_visible
	eye.tooltip_text = "Show or hide the whole data source"
	header.add_child(eye)
	var name_button := _name_button(layer.layer_name, layer, -1)
	name_button.add_theme_font_size_override("font_size", 15)
	header.add_child(name_button)
	var info := IconButton.new(IconButton.Kind.INFO)
	info.tooltip_text = "Show details about this data source"
	info.active = _info_shown.get(layer, false)
	header.add_child(info)
	var menu := IconButton.new(IconButton.Kind.MENU)
	menu.tooltip_text = "Show or hide the layers in this source"
	menu.disabled = items.is_empty()
	header.add_child(menu)
	group.add_child(header.get_parent())

	var info_label := _label(layer.get_info_text(), 12, TEXT_DIM)
	info_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	info_label.custom_minimum_size.x = LAYERS_WIDTH - 30
	info_label.visible = info.active
	group.add_child(info_label)
	_info_labels[layer] = info_label
	info.pressed.connect(func() -> void:
		info.active = not info.active
		info_label.visible = info.active
		_info_shown[layer] = info.active
		_fit_scroll.call_deferred())

	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 1)
	rows.visible = _expanded.get(layer, false) and not items.is_empty()
	group.add_child(rows)
	menu.active = rows.visible
	for item in items:
		rows.add_child(_item_row(layer, item.id, item.name))

	eye.pressed.connect(func() -> void:
		eye.active = not eye.active
		layer.set_layer_visible(eye.active)
		group.modulate = Color.WHITE if eye.active else Color(1, 1, 1, 0.6))
	group.modulate = Color.WHITE if layer.layer_visible else Color(1, 1, 1, 0.6)
	menu.pressed.connect(func() -> void:
		rows.visible = not rows.visible
		menu.active = rows.visible
		_expanded[layer] = rows.visible
		_fit_scroll.call_deferred())


func _item_row(layer: DataLayer, id: int, item_name: String) -> Control:
	var row := _row(layer, id)
	var indent := Control.new()
	indent.custom_minimum_size.x = 16
	row.add_child(indent)
	var eye := IconButton.new(IconButton.Kind.EYE, Vector2(26, 26))
	eye.active = layer.is_item_visible(id)
	eye.pressed.connect(func() -> void:
		eye.active = not eye.active
		layer.set_item_visible(id, eye.active))
	_item_eyes["%d:%d" % [layer.get_instance_id(), id]] = eye
	row.add_child(eye)
	row.add_child(_name_button(item_name, layer, id))
	var pin := IconButton.new(IconButton.Kind.PIN, Vector2(26, 26))
	pin.tooltip_text = "Go to this data"
	pin.pressed.connect(func() -> void: _focus(layer, id))
	row.add_child(pin)
	return row.get_parent()


## A row is a PanelContainer (for the selection highlight) holding an HBox;
## returns the HBox, whose parent is the row panel.
func _row(layer: DataLayer, id: int) -> HBoxContainer:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0, 0, 0, 0)
	style.set_corner_radius_all(4)
	style.set_content_margin_all(1)
	panel.add_theme_stylebox_override("panel", style)
	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 2)
	panel.add_child(hbox)
	_row_panels["%d:%d" % [layer.get_instance_id(), id]] = panel
	return hbox


func _name_button(text: String, layer: DataLayer, id: int) -> Button:
	var button := Button.new()
	button.text = text
	button.flat = true
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.focus_mode = Control.FOCUS_NONE
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for state in ["font_color", "font_hover_color", "font_pressed_color"]:
		button.add_theme_color_override(state, Color.WHITE)
	button.pressed.connect(func() -> void: layer.select_item(id))
	return button


func _focus(layer: DataLayer, id: int) -> void:
	var focus := layer.get_focus(id)
	var camera := get_viewport().get_camera_3d()
	if focus.is_empty() or camera == null or not camera.has_method("focus_on"):
		return
	camera.focus_on(focus.point, focus.get("distance", -1.0))
	layer.select_item(id)


# --- Information panel (left) ---

func _build_info_panel() -> void:
	_info_root = HBoxContainer.new()
	_info_root.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_info_root.offset_left = 16
	_info_root.offset_top = 16
	_info_root.add_theme_constant_override("separation", 0)
	add_child(_info_root)

	_info_panel = PanelContainer.new()
	_info_panel.custom_minimum_size.x = INFO_WIDTH
	_info_panel.add_theme_stylebox_override("panel", _style())
	_info_root.add_child(_info_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	_info_panel.add_child(box)
	box.add_child(_label("Information", 16))
	box.add_child(HSeparator.new())
	_info_title = _label("", 15)
	_info_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_info_title)
	_info_hint = _label("Click a cast, the ship track, or a layer to see its details.", 13, TEXT_DIM)
	_info_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_info_hint)
	_info_grid = GridContainer.new()
	_info_grid.columns = 2
	_info_grid.add_theme_constant_override("h_separation", 10)
	_info_grid.add_theme_constant_override("v_separation", 4)
	box.add_child(_info_grid)
	for field in DataLayer.META_FIELDS:
		_info_grid.add_child(_label(field, 13, TEXT_DIM))
		var value := _label("", 13)
		value.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		value.custom_minimum_size.x = 150
		value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_info_grid.add_child(value)
		_info_values[field] = value

	box.add_child(HSeparator.new())
	box.add_child(_label("Colorbars", 16))
	_info_box = VBoxContainer.new()
	_info_box.add_theme_constant_override("separation", 10)
	box.add_child(_info_box)

	_info_tab = IconButton.new(IconButton.Kind.CHEVRON_LEFT, Vector2(26, 44))
	_info_tab.flat = false
	_info_tab.tooltip_text = "Collapse or expand the information panel"
	_info_tab.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	var tab_style := _style(6, 0)
	for state in ["normal", "hover", "pressed"]:
		_info_tab.add_theme_stylebox_override(state, tab_style)
	_info_tab.pressed.connect(_toggle_info)
	_info_root.add_child(_info_tab)


## Same static section for every data layer: title, variable dropdown, gradient, scale labels.
func _add_bar(layer: DataLayer) -> void:
	var section := VBoxContainer.new()
	section.add_theme_constant_override("separation", 4)
	_info_box.add_child(section)
	section.add_child(_label(layer.layer_name, 14))
	var option := OptionButton.new()
	option.focus_mode = Control.FOCUS_NONE
	for variable_name in layer.get_variables():
		option.add_item(variable_name)
	option.visible = option.item_count > 0
	option.item_selected.connect(func(i: int) -> void: layer.set_variable(i))
	section.add_child(option)
	var gradient := TextureRect.new()
	gradient.custom_minimum_size = Vector2(0, 16)
	gradient.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	gradient.stretch_mode = TextureRect.STRETCH_SCALE
	section.add_child(gradient)
	var scale_row := HBoxContainer.new()
	section.add_child(scale_row)
	var lo := _label("", 12, TEXT_DIM)
	lo.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scale_row.add_child(lo)
	var hi := _label("", 12, TEXT_DIM)
	scale_row.add_child(hi)
	_bars[layer] = {"option": option, "texture": gradient, "lo": lo, "hi": hi}
	_update_bar(layer)


func _update_bar(layer: DataLayer) -> void:
	var bar: Dictionary = _bars.get(layer, {})
	if bar.is_empty():
		return
	var legend := layer.get_legend()
	bar.texture.texture = legend.get("texture")
	bar.lo.text = legend.get("lo", "")
	bar.hi.text = legend.get("hi", "")
	var option: OptionButton = bar.option
	if option.item_count > 0:
		option.select(layer.get_variable())
	bar.texture.get_parent().visible = not legend.is_empty()


func _on_item_state_changed(item_id: int, layer: DataLayer) -> void:
	var eye = _item_eyes.get("%d:%d" % [layer.get_instance_id(), item_id])
	if eye != null:
		eye.active = layer.is_item_visible(item_id)
		eye.queue_redraw()


func _refresh_info_text(layer: DataLayer) -> void:
	var label: Label = _info_labels.get(layer)
	if label != null:
		label.text = layer.get_info_text()


func _toggle_info() -> void:
	_info_open = not _info_open
	_info_tab.kind = IconButton.Kind.CHEVRON_LEFT if _info_open else IconButton.Kind.CHEVRON_RIGHT
	_info_tab.queue_redraw()
	var target := 16.0 if _info_open else -(_info_panel.size.x)
	create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT) \
		.tween_property(_info_root, "offset_left", target, 0.25)


func _on_selection_changed(layer: DataLayer, item_id: int, metadata: Dictionary) -> void:
	_selected_layer = layer
	_selected_item = item_id
	_show_metadata(metadata)
	_highlight_selection()


func _show_metadata(metadata: Dictionary) -> void:
	var has_data := not metadata.is_empty()
	_info_hint.visible = not has_data
	_info_grid.visible = has_data
	_info_title.text = metadata.get("title", "")
	var fields: Dictionary = metadata.get("fields", {})
	for field in _info_values:
		_info_values[field].text = fields.get(field, "")


func _highlight_selection() -> void:
	var selected_key := "%d:%d" % [_selected_layer.get_instance_id(), _selected_item] if _selected_layer else ""
	for key in _row_panels:
		var style := (_row_panels[key] as PanelContainer).get_theme_stylebox("panel") as StyleBoxFlat
		style.bg_color = ROW_SELECTED if key == selected_key else Color(0, 0, 0, 0)
