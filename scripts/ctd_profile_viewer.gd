extends DataLayer
## CTD casts as markers on the seafloor. Clicking a marker adds that cast's
## water-column viewer; the layers panel (or Esc) removes it. While a cast's
## column is on, its marker is hidden.

@export var terrain: BathymetryTerrain
@export var camera: Camera3D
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
var current := -1  # last selected cast
var parameter := 0
var _press := Vector2.ZERO
var _pressed := false
var _columns := {}  # cast index -> MeshInstance3D; a cast with a column hides its marker
var _marker_nodes: Array = []  # MeshInstance3D or null, aligned with profiles
var _markers: Node3D
var _status_text := ""
var _choice: PopupMenu
var _matches: Array[int] = []
var _error := ""


func _init() -> void:
	layer_name = "CTD"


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
	_marker_nodes.clear()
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
			_marker_nodes.append(null)
		elif floor_m >= 0.0:
			land += 1
			positions.append(null)
			_marker_nodes.append(null)
		else:
			pos.y = terrain.world_y(floor_m) + marker_mesh.radius + 0.03
			positions.append(pos)
			var marker := MeshInstance3D.new()
			marker.mesh = marker_mesh
			marker.position = pos
			marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			_markers.add_child(marker)
			_marker_nodes.append(marker)
		floors.append(floor_m)
	_status_text = "Markers: %d shown; %d off-grid, %d no terrain data, %d on land." % [
		profiles.size() - off_grid - no_data - land, off_grid, no_data, land]
	if off_grid + no_data + land > 0:
		print("CTD profiles: " + _status_text)
	if current >= 0 and positions[current] == null:
		current = -1
	_choice.hide()
	_refresh()
	items_changed.emit()
	info_changed.emit()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_pressed = true
			_press = event.position
		elif _pressed:
			_pressed = false
			if event.position.distance_to(_press) < 4.0 and _click(event.position):
				get_viewport().set_input_as_handled()
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		clear_columns()


func _click(screen: Vector2) -> bool:
	_matches.clear()
	if not layer_visible:
		return false
	for i in positions.size():
		if positions[i] == null or _columns.has(i):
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
		return false
	if _matches.size() == 1:
		_toggle_column(_matches[0])
	else:
		_choice.clear()
		for i in _matches:
			var p: Dictionary = profiles[i]
			_choice.add_item("%s | %s | %s %s" % [p.filenames[0], p.source_type, p.date, p.time])
		_choice.popup(Rect2i(Vector2i(screen), Vector2i.ZERO))
	return true


## Add or remove a cast's column; adding also selects it.
func _toggle_column(index: int) -> void:
	_choice.hide()
	if _columns.has(index):
		set_item_visible(index, false)
	else:
		set_item_visible(index, true)
		_select(index)
	item_state_changed.emit(index)


func _select(index: int) -> void:
	current = index
	selection_changed.emit(self, index, get_metadata(index))


func clear_columns() -> void:
	_choice.hide()
	var shown := _columns.keys()
	for column in _columns.values():
		column.queue_free()
	_columns.clear()
	for index in shown:
		_apply_cast_visibility(index)
		item_state_changed.emit(index)


func _set_column(index: int) -> void:
	if _columns.has(index):
		_columns[index].queue_free()
	var column := MeshInstance3D.new()
	column.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	column.position = Vector3(positions[index].x, 0, positions[index].z)
	column.mesh = _make_column(profiles[index].samples, -floors[index])
	column.visible = layer_visible
	_columns[index] = column
	add_child(column)


## Rebuild legend and every active column (parameter or terrain changed).
func _refresh() -> void:
	if not _markers:
		return
	for index in _columns.keys():
		if positions[index] == null:
			_columns[index].queue_free()
			_columns.erase(index)
		else:
			_set_column(index)
	_apply_visibility()
	legend_changed.emit()
	info_changed.emit()


func get_variables() -> Array:
	return NAMES.duplicate()


func get_variable() -> int:
	return parameter


func set_variable(index: int) -> void:
	parameter = index
	_refresh()


func get_legend() -> Dictionary:
	var r: Vector2 = ranges[parameter]
	if not is_finite(r.x):
		return {"texture": null, "lo": "No values", "hi": ""}
	return {"texture": _legend_texture(), "lo": "%.3f" % r.x, "hi": "%.3f %s" % [r.y, UNITS[parameter]]}


func get_info_text() -> String:
	if not _error.is_empty():
		return _error
	return "CTD casts. Click a yellow marker on the seafloor to show its column (the marker hides while its column is on). Esc clears all columns.\n\n" + _status_text


func get_items() -> Array:
	var items := []
	for i in positions.size():
		if positions[i] != null:
			items.append({"id": i, "name": "Cast %d" % (i + 1)})
	return items


## The cast eye shows or hides that cast's column; the marker is shown while it is off.
func set_item_visible(id: int, value: bool) -> void:
	if value and not _columns.has(id) and id >= 0 and id < positions.size() and positions[id] != null:
		_set_column(id)
	elif not value and _columns.has(id):
		_columns[id].queue_free()
		_columns.erase(id)
	_apply_cast_visibility(id)


func is_item_visible(id: int) -> bool:
	return _columns.has(id)


func _apply_visibility() -> void:
	for i in _marker_nodes.size():
		_apply_cast_visibility(i)


func _apply_cast_visibility(index: int) -> void:
	if index < _marker_nodes.size() and _marker_nodes[index]:
		_marker_nodes[index].visible = layer_visible and not _columns.has(index)
	if _columns.has(index):
		_columns[index].visible = layer_visible


func get_focus(id: int) -> Dictionary:
	if id < 0 or id >= positions.size() or positions[id] == null:
		return {}
	return {"point": terrain.to_global(positions[id]), "distance": radius_m * terrain.world_per_meter() * 40.0}


func get_metadata(id: int) -> Dictionary:
	if id < 0 or id >= profiles.size():
		return super(id)
	var p: Dictionary = profiles[id]
	var samples: Array = p.samples
	return make_metadata("Cast %d | %s" % [id + 1, p.filenames[0]], {
		"Instrument": "CTD (%s)" % p.source_type,
		"Time": "%s %s" % [p.date, p.time],
		"Latitude": "%.5f" % p.latitude,
		"Longitude": "%.5f" % p.longitude,
		"Depth range": "%.1f-%.1f m" % [samples[0][0], samples[-1][0]],
	})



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
	_markers = Node3D.new()
	add_child(_markers)
	_choice = PopupMenu.new()
	_choice.id_pressed.connect(func(id: int) -> void:
		if id >= 0 and id < _matches.size():
			_toggle_column(_matches[id]))
	add_child(_choice)
