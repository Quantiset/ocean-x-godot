extends Node3D

@export var terrain: BathymetryTerrain
@export var camera: Camera3D
@export var probe: WaterColumnProbe
@export_file("*.json") var data_path := "res://data/ctd_profiles.json"
@export var radius_m := 500.0
@export var hit_radius_px := 14.0

const TEXTURE_HEIGHT := 1024
const NO_DATA := Color("777b82")
const UNITS := ["degrees C", "PSU"]
const NAMES := ["Temperature", "Salinity"]

var profiles: Array = []
var ranges := [Vector2(INF, -INF), Vector2(INF, -INF)]
var positions: Array = []
var floors: Array = []
var current := -1
var parameter := 0
var _press := Vector2.ZERO
var _pressed := false
var _column: MeshInstance3D
var _markers: Node3D
var _info: Label
var _status: Label
var _legend: TextureRect
var _legend_text: Label
var _choice: OptionButton
var _matches: Array[int] = []
var _error := ""


func _ready() -> void:
	_build_ui()
	terrain.rebuilt.connect(_on_terrain_rebuilt)
	if _load_data() and not terrain.heights.is_empty():
		_on_terrain_rebuilt()
	else:
		_refresh()


func _load_data() -> bool:
	var text := FileAccess.get_file_as_string(data_path)
	if text.is_empty():
		return _fail("Cannot read %s. Run tools/convert_ctd.py." % data_path)
	var json := JSON.new()
	if json.parse(text) != OK:
		return _fail("Invalid profile JSON: %s" % json.get_error_message())
	var data = json.data
	if not data is Dictionary or data.get("schema_version") != 1 or not data.get("profiles") is Array or data.profiles.is_empty():
		return _fail("Invalid or unsupported profile data schema.")
	for profile in data.profiles:
		if not profile is Dictionary or not profile.get("samples") is Array or profile.samples.is_empty():
			return _fail("Invalid profile or empty samples in %s." % data_path)
		for key in ["id", "source_type", "date", "time"]:
			if not profile.get(key) is String:
				return _fail("Profile is missing %s." % key)
		if not profile.get("filenames") is Array or profile.filenames.is_empty():
			return _fail("Profile is missing filenames.")
		for filename in profile.filenames:
			if not filename is String:
				return _fail("Profile contains an invalid filename.")
		for key in ["easting", "northing", "latitude", "longitude"]:
			if not _finite_number(profile.get(key)):
				return _fail("Profile %s has invalid %s." % [profile.id, key])
		var previous := 0.0
		for sample in profile.samples:
			if not sample is Array or sample.size() != 3 or not _finite_number(sample[0]) or float(sample[0]) < previous:
				return _fail("Profile %s has invalid or unsorted depths." % profile.id)
			previous = float(sample[0])
			for v in 2:
				var value = sample[v + 1]
				if value != null:
					if not _finite_number(value):
						return _fail("Profile %s contains an invalid value." % profile.id)
					var r: Vector2 = ranges[v]
					ranges[v] = Vector2(minf(r.x, float(value)), maxf(r.y, float(value)))
	profiles = data.profiles
	return true


func _finite_number(value: Variant) -> bool:
	return (value is float or value is int) and is_finite(float(value))


func _fail(message: String) -> bool:
	_error = message
	push_error("CTD profiles: " + message)
	return false


func _on_terrain_rebuilt() -> void:
	if profiles.is_empty():
		return
	for child in _markers.get_children():
		child.queue_free()
	positions.clear()
	floors.clear()
	var off_grid := 0
	var no_data := 0
	var land := 0
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("ffdb43")
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var marker_mesh := SphereMesh.new()
	marker_mesh.radius = radius_m * terrain.world_per_meter() * 1.2
	marker_mesh.height = marker_mesh.radius * 2.0
	marker_mesh.material = material
	for p in profiles:
		var pos := terrain.utm_to_world(p.easting, p.northing)
		var grid := terrain.world_to_grid(pos)
		var floor_m := terrain.depth_at_world(pos)
		if is_nan(floor_m):
			if grid.x < 0 or grid.y < 0 or grid.x > int(terrain.meta.width) - 1 or grid.y > int(terrain.meta.height) - 1:
				off_grid += 1
			else:
				no_data += 1
			positions.append(null)
		elif floor_m >= 0.0:
			land += 1
			positions.append(null)
		else:
			pos.y = terrain.world_y(floor_m) + marker_mesh.radius + 0.03
			positions.append(pos)
			var marker := MeshInstance3D.new()
			marker.mesh = marker_mesh
			marker.position = pos
			marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			_markers.add_child(marker)
		floors.append(floor_m)
	_status.text = "Markers: %d shown; %d off-grid, %d no terrain data, %d on land." % [
		profiles.size() - off_grid - no_data - land, off_grid, no_data, land]
	if off_grid + no_data + land > 0:
		print("CTD profiles: " + _status.text)
	if current >= 0 and positions[current] == null:
		current = -1
	_choice.hide()
	_refresh()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_pressed = true
			_press = event.position
		elif _pressed:
			_pressed = false
			if event.position.distance_to(_press) < 4.0:
				_click(event.position)
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		if current >= 0 or _choice.visible:
			_clear()
		elif probe.current >= 0:
			probe.show_profile(-1)


func _click(screen: Vector2) -> void:
	_matches.clear()
	for i in positions.size():
		if positions[i] == null:
			continue
		var local: Vector3 = positions[i]
		var point := terrain.to_global(local)
		if camera.is_position_behind(point) or camera.unproject_position(point).distance_to(screen) > hit_radius_px:
			continue
		var origin := terrain.to_local(camera.global_position)
		var target := terrain.to_local(point)
		var direction := (target - origin).normalized()
		var hit = terrain.intersect_ray(origin, direction, origin.distance_to(target))
		if hit == null or origin.distance_to(hit) >= origin.distance_to(target) - 0.01:
			_matches.append(i)
	if _matches.is_empty():
		_clear()
		probe.probe_screen(screen)
	elif _matches.size() == 1:
		_select(_matches[0])
	else:
		probe.show_profile(-1)
		current = -1
		_column.mesh = null
		_choice.clear()
		_choice.add_item("Choose overlapping profile...")
		for i in _matches:
			var p: Dictionary = profiles[i]
			_choice.add_item("%s | %s | %s %s" % [p.filenames[0], p.source_type, p.date, p.time])
		_choice.selected = 0
		_choice.show()
		_refresh()
		_choice.show_popup()


func _select(index: int) -> void:
	probe.show_profile(-1)
	current = index
	_choice.hide()
	_refresh()


func _clear() -> void:
	current = -1
	_choice.hide()
	_refresh()


func _refresh() -> void:
	if not _info:
		return
	var r: Vector2 = ranges[parameter]
	if is_finite(r.x):
		_legend.texture = _legend_texture()
		_legend_text.text = "Global %s: %.3f to %.3f %s (no clipping)" % [NAMES[parameter], r.x, r.y, UNITS[parameter]]
	else:
		_legend.texture = null
		_legend_text.text = "No %s values in dataset." % NAMES[parameter].to_lower()
	if not _error.is_empty():
		_info.text = _error
		return
	if current < 0:
		_column.mesh = null
		_info.text = "Processed profiles: click a yellow marker.\nDrag to orbit; right/middle drag to pan; wheel to zoom.\nEsc clears the active viewer."
		return
	var p: Dictionary = profiles[current]
	var samples: Array = p.samples
	var floor_depth: float = -floors[current]
	var start: float = samples[0][0]
	var end: float = samples[-1][0]
	var count := 0
	var lo := INF
	var hi := -INF
	for sample in samples:
		if sample[parameter + 1] != null:
			var value := float(sample[parameter + 1])
			count += 1
			lo = minf(lo, value)
			hi = maxf(hi, value)
	var summary := "%d valid samples; %.3f to %.3f %s" % [count, lo, hi, UNITS[parameter]] if count else "No valid %s values." % NAMES[parameter].to_lower()
	_info.text = "%s | %s\nAliases: %s\n%s %s (time zone not specified)\n%.5f, %.5f\nSeafloor %.1f m; profile %.1f-%.1f m%s\n%s" % [
		p.source_type, p.filenames[0], ", ".join(p.filenames), p.date, p.time,
		p.latitude, p.longitude, floor_depth, start, end,
		" (extends below modeled floor)" if end > floor_depth else "", summary]
	_column.position = Vector3(positions[current].x, 0, positions[current].z)
	_column.mesh = _make_column(samples, floor_depth)


func _sample_at(samples: Array, depth: float, index: int) -> Variant:
	var lo := 0
	var hi := samples.size()
	while lo < hi:
		var mid := lo + ((hi - lo) >> 1)
		if float(samples[mid][0]) <= depth:
			lo = mid + 1
		else:
			hi = mid
	var left := lo - 1
	if left < 0:
		return null
	var a: Array = samples[left]
	if float(a[0]) == depth:
		return a[index]
	if lo >= samples.size() or a[index] == null or samples[lo][index] == null:
		return null
	var b: Array = samples[lo]
	return lerpf(float(a[index]), float(b[index]), inverse_lerp(float(a[0]), float(b[0]), depth))


func _color(value: Variant) -> Color:
	if value == null:
		return NO_DATA
	var r: Vector2 = ranges[parameter]
	var t := 0.5 if is_equal_approx(r.x, r.y) else inverse_lerp(r.x, r.y, float(value))
	return WaterColumnProbe._ramp(WaterColumnProbe.Variable.SPEED, t)


func _make_column(samples: Array, floor_depth: float) -> ArrayMesh:
	var start := float(samples[0][0])
	var end := float(samples[-1][0])
	var bottom := minf(end, floor_depth)
	if bottom <= start:
		return null
	var image := Image.create(1, TEXTURE_HEIGHT, false, Image.FORMAT_RGBA8)
	for i in TEXTURE_HEIGHT:
		var depth := lerpf(start, end, float(i) / float(TEXTURE_HEIGHT - 1))
		image.set_pixel(0, i, _color(_sample_at(samples, depth, parameter + 1)))
	var material := StandardMaterial3D.new()
	material.albedo_texture = ImageTexture.create_from_image(image)
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	material.texture_repeat = false
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var radius := radius_m * terrain.world_per_meter()
	var uv_bottom := inverse_lerp(start, end, bottom)
	for side in 32:
		var a := TAU * side / 32.0
		var b := TAU * (side + 1) / 32.0
		var top_a := Vector3(cos(a) * radius, terrain.world_y(-start), sin(a) * radius)
		var top_b := Vector3(cos(b) * radius, terrain.world_y(-start), sin(b) * radius)
		var bottom_a := Vector3(top_a.x, terrain.world_y(-bottom), top_a.z)
		var bottom_b := Vector3(top_b.x, terrain.world_y(-bottom), top_b.z)
		for vertex in [[top_a, 0.0], [top_b, 0.0], [bottom_b, uv_bottom], [top_a, 0.0], [bottom_b, uv_bottom], [bottom_a, uv_bottom]]:
			st.set_uv(Vector2(0.5, vertex[1]))
			st.add_vertex(vertex[0])
	st.set_material(material)
	return st.commit()


func _legend_texture() -> GradientTexture2D:
	var gradient := Gradient.new()
	var colors := PackedColorArray()
	var offsets := PackedFloat32Array()
	for i in 9:
		offsets.append(float(i) / 8.0)
		colors.append(WaterColumnProbe._ramp(WaterColumnProbe.Variable.SPEED, float(i) / 8.0))
	gradient.offsets = offsets
	gradient.colors = colors
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.width = 256
	texture.height = 12
	return texture


func _build_ui() -> void:
	_column = MeshInstance3D.new()
	_column.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_column)
	_markers = Node3D.new()
	add_child(_markers)
	var layer := CanvasLayer.new()
	add_child(layer)
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	panel.offset_left = -460
	panel.offset_right = -16
	panel.offset_top = 16
	panel.offset_bottom = 16
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.04, 0.07, 0.12, 0.9)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(12)
	panel.add_theme_stylebox_override("panel", style)
	layer.add_child(panel)
	var box := VBoxContainer.new()
	box.custom_minimum_size.x = 420
	box.add_theme_constant_override("separation", 6)
	panel.add_child(box)
	_info = Label.new()
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_info)
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_status)
	_choice = OptionButton.new()
	_choice.clip_text = true
	box.add_child(_choice)
	_choice.hide()
	_choice.item_selected.connect(func(index: int) -> void:
		if index > 0 and index <= _matches.size():
			_select(_matches[index - 1]))
	var select := OptionButton.new()
	select.add_item("Temperature")
	select.add_item("Salinity")
	select.add_item("Density (not available yet)")
	select.set_item_disabled(2, true)
	select.item_selected.connect(func(index: int) -> void:
		parameter = index
		_refresh())
	box.add_child(select)
	_legend = TextureRect.new()
	_legend.custom_minimum_size = Vector2(300, 12)
	_legend.stretch_mode = TextureRect.STRETCH_SCALE
	box.add_child(_legend)
	_legend_text = Label.new()
	box.add_child(_legend_text)
	var disclaimer := Label.new()
	disclaimer.text = "Processed profiles; values may include derived or modeled data.\nGray = missing data. No surface/bottom extrapolation."
	disclaimer.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(disclaimer)
	var clear := Button.new()
	clear.text = "Clear profile"
	clear.pressed.connect(_clear)
	box.add_child(clear)
