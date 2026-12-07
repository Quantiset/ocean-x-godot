extends SceneTree

var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error("CTD test: " + message)


func _near_color(a: Color, b: Color) -> bool:
	return absf(a.r - b.r) <= 1.0 / 255.0 and absf(a.g - b.g) <= 1.0 / 255.0 and absf(a.b - b.b) <= 1.0 / 255.0


func _run() -> void:
	var scene = load("res://scenes/bathymetry.tscn").instantiate()
	root.add_child(scene)
	await process_frame
	var viewer = scene.get_node("CTDProfileViewer")
	var terrain = scene.get_node("Terrain")
	var camera = scene.get_node("Camera")
	var probe = scene.get_node("WaterColumnProbe")
	_check(viewer.profiles.size() == 21, "expected 21 profiles")
	_check(viewer.positions.size() == 21, "markers must be initialized")
	var index := -1
	for i in viewer.positions.size():
		if viewer.positions[i] != null:
			index = i
			break
	if index < 0:
		_check(false, "expected at least one visible marker")
		_finish(scene)
		return
	var point: Vector3 = viewer.positions[index]
	_check(is_equal_approx(terrain.depth_at_world(point), viewer.floors[index]), "marker floor")
	viewer._select(index)
	_check(viewer.current == index and viewer._columns.is_empty(), "selection does not add a column")
	viewer._toggle_column(index)
	_check(viewer.current == index and viewer._columns.has(index) and viewer._columns[index].mesh != null, "profile column")
	_check(not viewer._marker_nodes[index].visible and viewer.is_item_visible(index), "column on hides marker")
	viewer.set_layer_visible(false)
	_check(not viewer._columns[index].visible, "layer eye hides column")
	viewer.set_layer_visible(true)
	_check(viewer._columns[index].visible and not viewer._marker_nodes[index].visible, "layer eye remembers column")
	viewer.set_item_visible(index, false)
	_check(viewer._marker_nodes[index].visible and not viewer._columns.has(index), "column off shows marker")
	viewer._toggle_column(index)
	viewer.set_variable(1)
	_check(viewer.get_legend().hi.contains("%") == false and viewer.get_variable() == 1 and viewer._columns.has(index), "parameter switch")
	var samples = [[0.0, 10.0, null], [10.0, 20.0, 2.0], [20.0, null, 2.0], [30.0, 40.0, 2.0]]
	_check(is_equal_approx(viewer._sample_at(samples, 5.0, 1), 15.0), "depth interpolation")
	_check(viewer._sample_at(samples, 15.0, 1) == null, "missing sample gap")
	_check(viewer._sample_at(samples, 0.0, 2) == null, "missing endpoint")
	_check(is_equal_approx(viewer._sample_at(samples, 15.0, 2), 2.0), "constant parameter")
	_check(viewer._sample_at([[1.0, 3.0, 4.0], [1.0, 5.0, null]], 1.0, 1) == 5.0, "repeated depths use last sample")
	viewer.parameter = 0
	var mesh = viewer._make_column(samples, 15.0)
	var vertices = mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var min_y := INF
	for vertex in vertices:
		min_y = minf(min_y, vertex.y)
	_check(is_equal_approx(min_y, terrain.world_y(-15.0)), "seafloor clipping")
	var image = mesh.surface_get_material(0).albedo_texture.get_image()
	_check(image.get_height() == 1024, "bounded texture")
	_check(_near_color(image.get_pixel(0, 0), viewer._color(10.0)), "shallow texture orientation")
	_check(image.get_pixel(0, 512).is_equal_approx(viewer.NO_DATA), "missing interval color")
	_check(_near_color(image.get_pixel(0, 1023), viewer._color(40.0)), "deep texture orientation")
	var saved_range = viewer.ranges[0]
	viewer.ranges[0] = Vector2(5.0, 5.0)
	_check(_near_color(viewer._color(5.0), WaterColumnProbe._ramp(WaterColumnProbe.Variable.SPEED, 0.5)), "constant dataset range")
	viewer.ranges[0] = saved_range
	var no_values = [[1.0, null, null], [2.0, null, null]]
	var no_values_mesh = viewer._make_column(no_values, 3.0)
	_check(no_values_mesh.surface_get_material(0).albedo_texture.get_image().get_pixel(0, 512).is_equal_approx(viewer.NO_DATA), "missing parameter")
	_check(is_nan(terrain.depth_at_world(Vector3(100000.0, 0, 100000.0))), "off-grid terrain")
	camera.target = point
	camera.distance = 20.0
	camera.yaw = 0.0
	camera.pitch = -50.0
	camera._apply()
	camera.make_current()
	await process_frame
	var screen: Vector2 = camera.unproject_position(terrain.to_global(point))
	viewer.clear_columns()
	await process_frame
	var matched: bool = viewer._click(screen)
	_check(matched and (viewer._columns.has(index) or viewer._matches.has(index)), "screen marker selection")
	viewer.clear_columns()
	var other: int = (index + 1) % viewer.positions.size()
	var saved = viewer.positions[other]
	viewer.positions[other] = point
	viewer._click(screen)
	_check(viewer._matches.has(index) and viewer._matches.has(other), "overlapping casts")
	viewer.positions[other] = saved
	viewer.set_item_visible(index, true)
	viewer._click(screen)
	_check(not viewer._matches.has(index) and not viewer._marker_nodes[index].visible, "cast with column is not clickable")
	viewer.set_layer_visible(false)
	_check(not viewer._marker_nodes[index].visible, "layer eye hides markers")
	viewer.set_layer_visible(true)
	viewer.set_item_visible(index, false)
	viewer._toggle_column(index)
	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE
	escape.pressed = true
	viewer._unhandled_input(escape)
	_check(viewer._columns.is_empty(), "escape clears CTD columns")
	probe.toggle_profile(0)
	probe.toggle_profile(1)
	_check(probe._columns.size() == 2, "ADCP columns accumulate")
	probe.set_layer_visible(false)
	_check(not probe._column_root.visible and probe._columns.size() == 2, "ADCP layer eye")
	probe.set_layer_visible(true)
	probe.set_item_visible(0, false)
	_check(probe._track.visible and not probe._column_root.visible, "ADCP column eye keeps track")
	probe.set_item_visible(0, true)
	_check(probe._column_root.visible and not probe.get_variables().is_empty() and probe.get_legend().has("texture"), "ADCP legend")
	probe._unhandled_input(escape)
	_check(probe._columns.is_empty(), "escape clears ADCP columns")
	viewer._toggle_column(index)
	terrain.rebuild()
	_check(viewer._columns.has(index) and viewer._columns[index].mesh != null, "terrain rebuild retains column")
	_finish(scene)


func _finish(scene: Node) -> void:
	scene.queue_free()
	if failures == 0:
		print("CTD viewer integration checks passed")
	quit(1 if failures else 0)
