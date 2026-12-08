class_name OceanFX
extends DataLayer
## The underwater look: a ray-marched water volume (colour absorption, haze and
## sun shafts), caustics and depth-dimmed light on the seafloor, a wavy surface,
## and drifting marine snow. Purely visual; it changes no data.
##
## It shows up in the layers panel as "Ocean": the group eye turns every effect
## off (back to the plain data view) and each row toggles one effect.
##   U  toggle all ocean effects

enum Effect { WATER, RAYS, CAUSTICS, SURFACE, SNOW }
const EFFECT_NAMES := ["Water haze & absorption", "Light rays", "Seafloor caustics", "Surface waves", "Marine snow"]

const VOLUME_SHADER := preload("res://shaders/water_volume.gdshader")
const SURFACE_SHADER := preload("res://shaders/water_surface.gdshader")
const SEAFLOOR_SHADER := preload("res://shaders/seafloor.gdshader")
const SNOW_SHADER := preload("res://shaders/marine_snow.gdshader")

@export var terrain: BathymetryTerrain
@export var camera: Camera3D
@export var sun: DirectionalLight3D
@export var world_environment: WorldEnvironment

@export_group("Water")
## Multiplies how far you can see through the water. 2 = twice as clear.
@export_range(0.25, 4.0) var clarity := 1.0:
	set(v): clarity = v; _update_uniforms()
## How much murkier the water gets once the camera is below the surface.
## Above it the map stays readable; below it you get the deep-sea look.
@export_range(1.0, 6.0) var underwater_murk := 3.5:
	set(v): underwater_murk = v; _update_uniforms()
## Light lost per world unit, red/green/blue. Red goes first, like real seawater.
@export var absorption := Vector3(0.075, 0.028, 0.014):
	set(v): absorption = v; _update_uniforms()
## How much the seafloor colours darken and turn blue with depth. 0 = untouched data colours.
@export_range(0.0, 1.0) var depth_darkening := 0.3:
	set(v): depth_darkening = v; _update_uniforms()
## Ray-march samples per pixel. Lower is faster.
@export_range(8, 128) var quality_steps := 40:
	set(v): quality_steps = v; _update_uniforms()
## How far the open ocean reaches past the survey, as a multiple of the terrain size.
@export_range(1.0, 16.0) var ocean_extent := 10.0

@export_group("Light")
@export_range(0.0, 3.0) var rays_strength := 1.0:
	set(v): rays_strength = v; _update_uniforms()
@export_range(0.0, 4.0) var caustic_strength := 0.9:
	set(v): caustic_strength = v; _update_uniforms()

@export_group("Marine snow")
## Snow only appears with the camera underwater; its spread follows the zoom up to this.
@export var snow_max_distance := 20.0
@export_range(100, 20000) var snow_amount := 3000

var surface_y := 0.0
var _enabled := [true, true, true, true, true]
var _volume: MeshInstance3D
var _surface: MeshInstance3D
var _snow: GPUParticles3D
var _snow_process: ParticleProcessMaterial
var _snow_mesh: QuadMesh
var _volume_mat: ShaderMaterial
var _surface_mat: ShaderMaterial
var _floor_mat: ShaderMaterial
var _env_backup := {}
var _sky_backup := {}
var _snow_scale := -1.0
var _murk := 1.0  # current absorption multiplier, eased toward underwater_murk below the surface


func _init() -> void:
	layer_name = "Ocean"


func _ready() -> void:
	_build()
	if terrain:
		terrain.rebuilt.connect(_fit_to_terrain)
		_fit_to_terrain()
	_apply()


func _build() -> void:
	_volume_mat = ShaderMaterial.new()
	_volume_mat.shader = VOLUME_SHADER
	_volume_mat.render_priority = -10  # under the surface and anything else see-through
	_volume = MeshInstance3D.new()
	_volume.name = "WaterVolume"
	_volume.mesh = BoxMesh.new()
	_volume.material_override = _volume_mat
	_volume.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_volume.extra_cull_margin = 16384.0  # never frustum-cull: the camera is often inside it
	add_child(_volume)

	_surface_mat = ShaderMaterial.new()
	_surface_mat.shader = SURFACE_SHADER
	_surface_mat.render_priority = 10
	_surface = MeshInstance3D.new()
	_surface.name = "WaterSurface"
	_surface.mesh = PlaneMesh.new()
	_surface.material_override = _surface_mat
	_surface.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_surface)

	_floor_mat = ShaderMaterial.new()
	_floor_mat.shader = SEAFLOOR_SHADER

	var snow_mat := ShaderMaterial.new()
	snow_mat.shader = SNOW_SHADER
	_snow_mesh = QuadMesh.new()
	_snow_mesh.material = snow_mat
	_snow_process = ParticleProcessMaterial.new()
	_snow_process.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	_snow_process.direction = Vector3.DOWN
	_snow_process.spread = 180.0
	_snow_process.scale_min = 0.4
	_snow_process.scale_max = 1.2
	_snow_process.turbulence_enabled = true
	_snow_process.turbulence_noise_scale = 4.0
	_snow_process.turbulence_noise_speed_random = 0.3
	_snow_process.color = Color(1, 1, 1)
	_snow = GPUParticles3D.new()
	_snow.name = "MarineSnow"
	_snow.amount = snow_amount
	_snow.lifetime = 14.0
	_snow.preprocess = 14.0
	_snow.local_coords = false
	_snow.draw_pass_1 = _snow_mesh
	_snow.process_material = _snow_process
	_snow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_snow)


## Size the water box and surface to the terrain, with open ocean around it.
func _fit_to_terrain() -> void:
	if not terrain or not terrain.mesh:
		return
	var aabb := terrain.global_transform * terrain.get_aabb()
	surface_y = terrain.global_position.y
	var center := aabb.get_center()
	var size := Vector2(aabb.size.x, aabb.size.z) * ocean_extent
	var floor_y := minf(aabb.position.y, surface_y - 1.0) - 0.5
	(_volume.mesh as BoxMesh).size = Vector3(size.x, surface_y - floor_y, size.y)
	_volume.global_position = Vector3(center.x, (surface_y + floor_y) * 0.5, center.z)
	_volume_mat.set_shader_parameter("box_min", Vector3(center.x - size.x * 0.5, floor_y, center.z - size.y * 0.5))
	_volume_mat.set_shader_parameter("box_max", Vector3(center.x + size.x * 0.5, surface_y, center.z + size.y * 0.5))
	(_surface.mesh as PlaneMesh).size = size
	_surface.global_position = Vector3(center.x, surface_y, center.z)
	for mat in [_floor_mat, _snow_mesh.material]:
		mat.set_shader_parameter("surface_y", surface_y)
	_update_uniforms()


func _update_uniforms() -> void:
	if not _volume_mat:
		return
	var a := absorption * _murk / clarity
	var water_on: bool = _on(Effect.WATER)
	_volume_mat.set_shader_parameter("absorption", a)
	_volume_mat.set_shader_parameter("scattering", 0.012 * _murk / clarity)
	_volume_mat.set_shader_parameter("steps", quality_steps if _on(Effect.RAYS) else mini(quality_steps, 16))
	_volume_mat.set_shader_parameter("rays_strength", rays_strength if _on(Effect.RAYS) else 0.0)
	_floor_mat.set_shader_parameter("absorption", a)
	_floor_mat.set_shader_parameter("depth_darkening", depth_darkening if water_on else 0.0)
	_floor_mat.set_shader_parameter("caustic_strength", caustic_strength if _on(Effect.CAUSTICS) else 0.0)
	if sun:
		for mat in [_volume_mat, _floor_mat]:
			mat.set_shader_parameter("sun_color", sun.light_color)
		_volume_mat.set_shader_parameter("sun_energy", 2.2 * sun.light_energy)


func _on(effect: Effect) -> bool:
	return layer_visible and _enabled[effect]


## Show the nodes and settings for the effects that are on.
func _apply() -> void:
	if not _volume:
		return
	# The volume also draws the shafts, so it stays on if either is wanted.
	_volume.visible = _on(Effect.WATER) or _on(Effect.RAYS)
	_surface.visible = _on(Effect.SURFACE)
	_snow.visible = _on(Effect.SNOW)
	if terrain:
		var floor_fx := _on(Effect.WATER) or _on(Effect.CAUSTICS)
		terrain.material_override = _floor_mat if floor_fx else null
	_set_environment(layer_visible)
	_update_uniforms()


func _process(_delta: float) -> void:
	if not layer_visible or not camera:
		return
	if sun:
		var to_sun := sun.global_basis.z.normalized()
		if to_sun.y < 0.05:
			to_sun = Vector3(to_sun.x, 0.05, to_sun.z).normalized()
		for mat in [_volume_mat, _floor_mat]:
			mat.set_shader_parameter("sun_dir", to_sun)
	# Ease into the murk as the camera crosses the surface.
	var below := clampf((surface_y - camera.global_position.y) / 0.3, 0.0, 1.0)
	var murk := lerpf(1.0, underwater_murk, below)
	if not is_equal_approx(murk, _murk):
		_murk = murk
		_update_uniforms()
	_update_snow()


func _update_snow() -> void:
	var underwater := camera.global_position.y < surface_y
	var dist: float = camera.get("distance") if "distance" in camera else 10.0
	var want := _on(Effect.SNOW) and underwater
	_snow.emitting = want
	if not want:
		return
	# Scale the snow with the view so it reads the same at any zoom.
	# Near the surface the view is close-up even if the orbit distance is large.
	var depth := surface_y - camera.global_position.y
	var scale := clampf(minf(dist, 1.0 + depth * 2.0), 0.5, snow_max_distance)
	var forward := -camera.global_basis.z
	var center := camera.global_position + forward * scale * 0.6
	center.y = minf(center.y, surface_y - scale * 0.2)
	_snow.global_position = center
	if absf(scale - _snow_scale) > _snow_scale * 0.15:
		_snow_scale = scale
		_snow_process.emission_box_extents = Vector3(1.0, 0.6, 1.0) * scale * 0.7
		_snow_process.gravity = Vector3(0, -0.004, 0) * scale
		_snow_process.initial_velocity_min = 0.0
		_snow_process.initial_velocity_max = 0.01 * scale
		_snow_process.turbulence_influence_min = 0.02
		_snow_process.turbulence_influence_max = 0.06
		_snow_mesh.size = Vector2.ONE * scale * 0.0018
		_snow.visibility_aabb = AABB(-Vector3.ONE * scale * 2.0, Vector3.ONE * scale * 4.0)


## A sky and grade that suit the ocean; the scene's own settings come back when off.
func _set_environment(on: bool) -> void:
	if not world_environment or not world_environment.environment:
		return
	var env := world_environment.environment
	var sky_mat := env.sky.sky_material as ProceduralSkyMaterial if env.sky else null
	var env_values := {
		"glow_enabled": true,
		"glow_intensity": 0.35,
		"glow_bloom": 0.04,
		"glow_hdr_threshold": 1.2,
		"ssao_enabled": true,
		"ssao_radius": 2.0,
		"ssao_intensity": 1.5,
		"ambient_light_energy": 0.45,
	}
	var sky_values := {
		"sky_top_color": Color("2a5d93"),
		"sky_horizon_color": Color("9cc3d8"),
		"ground_horizon_color": Color("4a8199"),
		"ground_bottom_color": Color("0e3550"),
		"sun_angle_max": 20.0,
	}
	if on:
		if _env_backup.is_empty():
			for key in env_values:
				_env_backup[key] = env.get(key)
			if sky_mat:
				for key in sky_values:
					_sky_backup[key] = sky_mat.get(key)
		for key in env_values:
			env.set(key, env_values[key])
		if sky_mat:
			for key in sky_values:
				sky_mat.set(key, sky_values[key])
		_volume_mat.set_shader_parameter("sky_color", sky_values.sky_horizon_color)
	elif not _env_backup.is_empty():
		for key in _env_backup:
			env.set(key, _env_backup[key])
		if sky_mat:
			for key in _sky_backup:
				sky_mat.set(key, _sky_backup[key])
		_env_backup.clear()
		_sky_backup.clear()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_U:
		set_layer_visible(not layer_visible)
		items_changed.emit()  # so the panel's eye follows


# --- DataLayer API ---

func get_items() -> Array:
	var items := []
	for i in EFFECT_NAMES.size():
		items.append({"id": i, "name": EFFECT_NAMES[i]})
	return items


func set_item_visible(id: int, value: bool) -> void:
	if id >= 0 and id < _enabled.size():
		_enabled[id] = value
		_apply()


func is_item_visible(id: int) -> bool:
	return id >= 0 and id < _enabled.size() and _enabled[id]


func _apply_visibility() -> void:
	_apply()


## Nothing to show in the information panel; the effects are not data.
func select_item(_id: int) -> void:
	pass


func get_info_text() -> String:
	return "Visual effects only; no data. Water absorbs red light first, so deep and distant areas turn blue. Turn this layer off to compare raw data colours.\n\nU toggles every effect. Q/E take the camera down through the surface and back up; right-drag to look around; underwater, W swims where you look. The hint at the bottom of the screen lists every control."
