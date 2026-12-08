extends SceneTree
## Camera controls against the real scene, with simulated input.
##   godot --headless --path . --fixed-fps 60 --script res://tools/test_camera.gd

var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error("FAIL: " + message)
	else:
		print("ok: " + message)


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _key(code: Key, pressed: bool) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.keycode = code
	e.pressed = pressed
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func _run() -> void:
	var scene: Node = load("res://scenes/bathymetry.tscn").instantiate()
	root.add_child(scene)
	await _frames(3)
	var cam: Camera3D = scene.get_node("Camera")
	var terrain: BathymetryTerrain = scene.get_node("Terrain")

	# From the default overview, holding Q (with Shift) must reach underwater in a few seconds.
	cam.target = Vector3(20, 0, 28)
	cam.distance = 250.0
	cam.pitch = -50.0
	cam.yaw = 0.0
	cam._apply()
	var start_y := cam.global_position.y
	_key(KEY_SHIFT, true)
	_key(KEY_Q, true)
	var frames := 0
	while cam.global_position.y >= 0.0 and frames < 60 * 10:
		await process_frame
		frames += 1
	_check(cam.global_position.y < 0.0, "Q+Shift dives from %.0f to below the surface (took %.1f s)" % [start_y, frames / 60.0])
	# Keep going down: it must stop on the seafloor, not pass through it.
	await _frames(60 * 6)
	_key(KEY_Q, false)
	_key(KEY_SHIFT, false)
	var floor_d := terrain.depth_at_world(terrain.to_local(cam.global_position))
	var floor_y := terrain.world_y(floor_d) if not is_nan(floor_d) else terrain.get_aabb().position.y
	_check(cam.global_position.y >= floor_y, "camera stays above the seafloor (cam %.2f, floor %.2f)" % [cam.global_position.y, floor_y])

	# Without Shift, Q from 190 units up should still get under within ~8 s.
	cam.target = Vector3(20, 0, 28)
	cam.distance = 250.0
	cam.pitch = -50.0
	cam._apply()
	_key(KEY_Q, true)
	frames = 0
	while cam.global_position.y >= 0.0 and frames < 60 * 12:
		await process_frame
		frames += 1
	_key(KEY_Q, false)
	_check(frames < 60 * 8, "plain Q dives in under 8 s (took %.1f s)" % (frames / 60.0))

	# E brings it back up through the surface.
	_key(KEY_E, true)
	frames = 0
	while cam.global_position.y < 0.5 and frames < 60 * 10:
		await process_frame
		frames += 1
	_key(KEY_E, false)
	_check(cam.global_position.y >= 0.5, "E rises back above the surface (took %.1f s)" % (frames / 60.0))

	# Looking around (right drag) keeps the camera where it is.
	var before := cam.global_position
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_RIGHT
	press.pressed = true
	cam._unhandled_input(press)
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(120, -200)
	motion.button_mask = MOUSE_BUTTON_MASK_RIGHT
	cam._unhandled_input(motion)
	press.pressed = false
	cam._unhandled_input(press)
	_check(cam.global_position.distance_to(before) < 1e-3, "right-drag look keeps the camera in place")
	_check(cam.pitch > -50.0 + 40.0, "dragging up looks up (pitch %.1f)" % cam.pitch)

	# Wheel zoom moves toward the point under the cursor.
	cam.target = Vector3(20, -9, 28)
	cam.distance = 60.0
	cam.pitch = -45.0
	cam._apply()
	var centre := root.get_visible_rect().size * 0.5
	var hit = cam._pick(centre)
	_check(hit != null, "picking the terrain at the screen centre")
	if hit != null:
		var d0 := cam.global_position.distance_to(hit)
		for i in 5:
			cam._zoom_toward(centre, 0.15)
		var d1 := cam.global_position.distance_to(hit)
		_check(d1 < d0 * 0.5, "wheel zoom closes in on the cursor point (%.1f -> %.1f)" % [d0, d1])

	# Underwater, W swims along the view direction (here: down toward the floor).
	cam.target = Vector3(20, -6, 28)
	cam.distance = 3.0
	cam.pitch = -60.0
	cam._apply()
	var y0 := cam.global_position.y
	_key(KEY_W, true)
	await _frames(30)
	_key(KEY_W, false)
	_check(cam.global_position.y < y0 - 0.05, "W underwater swims along the look direction (y %.2f -> %.2f)" % [y0, cam.global_position.y])

	print("camera checks: %d failure(s)" % failures)
	quit(1 if failures else 0)
