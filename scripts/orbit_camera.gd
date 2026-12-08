extends Camera3D
## Map camera that can also dive and swim.
##   Left drag            orbit around what's at the centre of the screen
##   Right drag           look around from where you are
##   Middle / Shift+left  pan
##   Wheel                zoom toward the cursor
##   W/A/S/D              move (underwater, W swims where you look)
##   Q/E (or Ctrl/Space)  move the camera straight down / up, through the surface
##   Shift                4x faster
##   F                    fly to the point under the cursor
##   H                    hide / show the controls hint
## The state is an orbit (target, distance, yaw, pitch); every move keeps it
## consistent, so other scripts can set those and call _apply().

@export var target := Vector3.ZERO
@export var distance := 250.0
@export var yaw := 0.0
@export var pitch := -50.0
## Keeps the camera above the seafloor and lets clicks find the terrain. Optional.
@export var terrain: BathymetryTerrain
@export var pitch_min := -89.0
@export var pitch_max := 89.0
## How far above the seafloor the camera stays, in world units.
@export var floor_clearance := 0.05
## Sea surface height in world units.
@export var surface_y := 0.0
@export var mouse_sensitivity := 0.25
## Movement speed per unit of height above the water (above it) or per unit of
## room above the seafloor (below it), per second.
@export var move_speed := 1.2
@export var show_hint := true

var _looking := false  # right button held: look in place
var _look_from := Vector2.ZERO  # cursor position to restore after looking
var _drag_scale := 0.1  # pan units per pixel, measured when a drag starts
var _hint: Label


func _ready() -> void:
	if "--screenshots" not in OS.get_cmdline_user_args():
		_build_hint()
	_apply()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		_on_mouse_button(event)
	elif event is InputEventMouseMotion:
		_on_mouse_motion(event)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_F:
			var hit = _pick(get_viewport().get_mouse_position())
			if hit != null:
				focus_on(hit, clampf(global_position.distance_to(hit) * 0.3, 0.5, 60.0))
		elif event.keycode == KEY_H and _hint:
			_hint.visible = not _hint.visible


func _on_mouse_button(event: InputEventMouseButton) -> void:
	match event.button_index:
		MOUSE_BUTTON_LEFT:
			if event.pressed:
				if event.shift_pressed:
					_drag_scale = _pan_scale()
				else:
					_repivot()
		MOUSE_BUTTON_MIDDLE:
			if event.pressed:
				_drag_scale = _pan_scale()
		MOUSE_BUTTON_RIGHT:
			if event.pressed and not _looking:
				_look_from = event.position
				Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			elif not event.pressed and _looking:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
				Input.warp_mouse(_look_from)
			_looking = event.pressed
		MOUSE_BUTTON_WHEEL_UP:
			if event.pressed:
				_zoom_toward(event.position, 0.15)
		MOUSE_BUTTON_WHEEL_DOWN:
			if event.pressed:
				_zoom_toward(event.position, -0.18)


func _on_mouse_motion(event: InputEventMouseMotion) -> void:
	var rel: Vector2 = event.relative * mouse_sensitivity
	if _looking:
		var pos := global_position
		yaw -= rel.x
		pitch = clampf(pitch - rel.y, pitch_min, pitch_max)
		target = pos - _rotation() * Vector3(0, 0, distance)  # stay put, turn the view
		_apply()
	elif event.button_mask & MOUSE_BUTTON_MASK_MIDDLE \
			or (event.button_mask & MOUSE_BUTTON_MASK_LEFT and event.shift_pressed):
		var s := _drag_scale
		target -= global_basis.x * event.relative.x * s
		target += Vector3(global_basis.z.x, 0, global_basis.z.z).normalized() * -event.relative.y * s
		_apply()
	elif event.button_mask & MOUSE_BUTTON_MASK_LEFT:
		yaw -= rel.x
		pitch = clampf(pitch - rel.y, pitch_min, pitch_max)
		_apply()


func _process(delta: float) -> void:
	var move := Vector3.ZERO
	if Input.is_physical_key_pressed(KEY_W): move.z -= 1.0
	if Input.is_physical_key_pressed(KEY_S): move.z += 1.0
	if Input.is_physical_key_pressed(KEY_A): move.x -= 1.0
	if Input.is_physical_key_pressed(KEY_D): move.x += 1.0
	if Input.is_physical_key_pressed(KEY_E) or Input.is_physical_key_pressed(KEY_SPACE): move.y += 1.0
	if Input.is_physical_key_pressed(KEY_Q) or Input.is_physical_key_pressed(KEY_CTRL): move.y -= 1.0
	if move == Vector3.ZERO or get_viewport().gui_get_focus_owner() is LineEdit:
		return
	var speed := _speed_reference() * move_speed * delta
	if Input.is_physical_key_pressed(KEY_SHIFT):
		speed *= 4.0
	var underwater := global_position.y < surface_y
	var step: Vector3
	if underwater:
		# Swim: forward is wherever the camera looks.
		step = (global_basis.x * move.x + global_basis.z * move.z) * speed
	else:
		step = Basis(Vector3.UP, deg_to_rad(yaw)) * Vector3(move.x, 0.0, move.z) * speed
	step.y += move.y * speed
	target += step  # moves the camera and its pivot together
	_apply()


## Units per second at speed 1: the camera's height above the water, or below
## it the room to the seafloor. Fast when high, slow near the surface and floor.
func _speed_reference() -> float:
	var y := global_position.y - surface_y
	if y > 0.0:
		return clampf(y + 0.4, 0.4, 2000.0)
	# Ramp up from the surface speed so crossing it feels continuous.
	var room := global_position.y - _floor_y(global_position) + floor_clearance
	var ramp := 0.4 - y * 1.5
	return clampf(minf(room if is_finite(room) else 2.5, ramp), 0.3, 2.5)


func _pan_scale() -> float:
	var hit = _pick(get_viewport().get_visible_rect().size * 0.5)
	var d: float = global_position.distance_to(hit) if hit != null else distance
	return d * 0.0015


## Orbit around the terrain at the centre of the view, without moving the camera.
func _repivot() -> void:
	var hit = _pick(get_viewport().get_visible_rect().size * 0.5)
	if hit == null:
		return
	var d := global_position.distance_to(hit)
	if d > 0.05:
		distance = d
		target = global_position - _rotation() * Vector3(0, 0, distance)


## Move toward (fraction > 0) or away from the point under the cursor, keeping the view direction.
func _zoom_toward(screen: Vector2, fraction: float) -> void:
	var hit = _pick(screen)
	var pos := global_position
	var aim: Vector3 = hit if hit != null else pos + project_ray_normal(screen) * distance
	var to := aim - pos
	if fraction > 0.0 and to.length() * (1.0 - fraction) < 0.05:
		return
	var new_pos := pos + to * fraction
	distance = clampf(distance * (1.0 - fraction), 0.2, 4000.0)
	target = new_pos - _rotation() * Vector3(0, 0, distance)
	_apply()


## First terrain point under a screen position (global), the sea surface if the
## ray misses the terrain from above, or null.
func _pick(screen: Vector2) -> Variant:
	var origin := project_ray_origin(screen)
	var dir := project_ray_normal(screen)
	if terrain and not terrain.heights.is_empty():
		var hit = terrain.intersect_ray(terrain.to_local(origin), terrain.global_basis.inverse() * dir, far)
		if hit != null:
			return terrain.to_global(hit)
	if origin.y > surface_y and dir.y < -1e-4:
		return origin + dir * ((surface_y - origin.y) / dir.y)
	return null


## Smoothly move the orbit target (and optionally the distance) to a point.
func focus_on(point: Vector3, new_distance := -1.0) -> void:
	var from_target := target
	var from_distance := distance
	var to_distance := new_distance if new_distance > 0.0 else distance
	var tween := create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tween.tween_method(func(t: float) -> void:
		target = from_target.lerp(point, t)
		distance = lerpf(from_distance, to_distance, t)
		_apply(), 0.0, 1.0, 0.6)


func _rotation() -> Basis:
	return Basis.from_euler(Vector3(deg_to_rad(pitch), deg_to_rad(yaw), 0))


func _apply() -> void:
	var pos := target + _rotation() * Vector3(0, 0, distance)
	# Slide along the seafloor instead of going through it.
	var lift := _floor_y(pos) - pos.y
	if lift > 0.0:
		pos.y += lift
		target.y += lift
	look_at_from_position(pos, target, Vector3.UP if absf(pitch) < 89.9 else Vector3.FORWARD)


## World height the camera must stay above at a point. Off the map (open
## ocean) that is the deepest point of the terrain; -INF with no terrain.
func _floor_y(p: Vector3) -> float:
	if not terrain or terrain.heights.is_empty() or terrain.meta.is_empty():
		return -INF
	var local := terrain.to_local(p)
	var d := terrain.depth_at_world(local)
	if is_nan(d):
		return terrain.to_global(terrain.get_aabb().position).y + floor_clearance
	return terrain.to_global(Vector3(local.x, terrain.world_y(d), local.z)).y + floor_clearance


func _build_hint() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	_hint = Label.new()
	_hint.text = "Left drag orbit  ·  Right drag look  ·  Middle drag pan  ·  Wheel zoom to cursor  ·  W/A/S/D move  ·  Q/E down/up (dive)  ·  Shift fast  ·  F fly to cursor  ·  H hide"
	_hint.add_theme_font_size_override("font_size", 13)
	_hint.add_theme_color_override("font_color", Color(1, 1, 1, 0.75))
	_hint.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.6))
	_hint.add_theme_constant_override("shadow_offset_x", 1)
	_hint.add_theme_constant_override("shadow_offset_y", 1)
	_hint.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_hint.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_hint.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_hint.offset_bottom = -12
	_hint.visible = show_hint
	layer.add_child(_hint)
