class_name SpringArmCharacter
extends Node3D

signal perspective_changed(first_person: bool)

@export_category("Objects")
@export var _spring_arm: SpringArm3D = null
@export var _first_person_anchor: Node3D = null
@export var _skeleton: Skeleton3D = null

@export_category("Camera Perspective")
@export_range(0.0, 10.0, 0.05) var third_person_distance := 5.0
@export_range(0.0, 1.0, 0.05) var first_person_distance := 0.0
@export_range(0.0, 3.0, 0.05) var third_person_height := 2.0
@export_range(1.0, 179.0, 1.0) var third_person_fov := 75.0
@export_range(1.0, 179.0, 1.0) var first_person_fov := 90.0
@export_range(1.0, 30.0, 0.5) var perspective_transition_speed := 8.0
@export_range(0.0, 15.0, 0.5) var sprint_fov_kick := 5.0

# Разворот камеры на 180° (для 3-го и 1-го лица независимо)
@export var flip_third_person_yaw: bool = true
@export var flip_first_person_yaw: bool = true

@export_category("Look Limits")
@export_range(-89.0, 0.0, 1.0) var third_person_pitch_min_deg := -65.0
@export_range(0.0, 89.0, 1.0) var third_person_pitch_max_deg := 50.0
@export_range(-89.0, 0.0, 1.0) var first_person_pitch_min_deg := -85.0
@export_range(0.0, 89.0, 1.0) var first_person_pitch_max_deg := 85.0

@export_category("Input")
@export_range(0.0005, 0.02, 0.0005) var mouse_sensitivity := 0.005
@export var invert_y := false

@export_category("Zoom")
@export_range(0.5, 5.0, 0.1) var min_zoom_distance := 1.5
@export_range(2.0, 20.0, 0.1) var max_zoom_distance := 10.0
@export_range(0.1, 2.0, 0.05) var zoom_step := 0.6
@export_range(1.0, 30.0, 0.5) var zoom_smooth_speed := 12.0

@export_category("First Person Head")
@export var follow_head_bone_in_first_person: bool = false
@export var first_person_eye_height: float = 1.65
@export var first_person_head_bone: StringName = &"mixamorig_Head"
@export var first_person_eye_bone: StringName = &"mixamorig_Head"
@export var first_person_fallback_bone: StringName = &"mixamorig_Head"
@export var head_camera_local_offset: Vector3 = Vector3(0.0, 0.02, 0.0)

var is_first_person := false

var _yaw := 0.0
var _pitch := 0.0
var _target_distance := 5.0
var _current_tp_length := 5.0
var _fp_blend := 0.0
var _sprint_blend := 0.0
var _sprinting := false
var _camera: Camera3D = null
var _level_scene: Node = null

var _eye_offset_in_head_space := Vector3.ZERO
var _has_cached_eye_offset := false


func _ready() -> void:
	_level_scene = get_tree().get_current_scene()

	if not _spring_arm:
		_spring_arm = get_node_or_null("SpringArm3D") as SpringArm3D

	if not _first_person_anchor:
		_first_person_anchor = get_node_or_null(
			"../GodotRobot3D/FirstPersonCameraSource/FirstPersonCameraAnchor"
		) as Node3D

	if _spring_arm:
		_camera = _spring_arm.get_node_or_null("Camera3D") as Camera3D

		if _spring_arm.collision_mask == 0:
			_spring_arm.collision_mask = 1

		if _spring_arm.shape == null:
			var sphere := SphereShape3D.new()
			sphere.radius = 0.25
			_spring_arm.shape = sphere

		if _spring_arm.margin <= 0.0:
			_spring_arm.margin = 0.05

		var parent := get_parent()
		if parent is CollisionObject3D:
			_spring_arm.add_excluded_object((parent as CollisionObject3D).get_rid())

	# _yaw хранит логический угол без разворота.
	_yaw = wrapf(rotation.y, -PI, PI)
	_pitch = _spring_arm.rotation.x if _spring_arm else 0.0
	_target_distance = clampf(third_person_distance, min_zoom_distance, max_zoom_distance)
	_current_tp_length = _target_distance
	_fp_blend = 1.0 if is_first_person else 0.0
	_cache_eye_offset()
	_apply_axis_lock()


func set_skeleton(skel: Skeleton3D) -> void:
	_skeleton = skel
	_has_cached_eye_offset = false
	_cache_eye_offset()


func set_sprinting(active: bool) -> void:
	_sprinting = active


func get_look_yaw() -> float:
	return _yaw


func get_look_pitch() -> float:
	return _pitch


func _cache_eye_offset() -> void:
	_has_cached_eye_offset = false
	if not _skeleton:
		return

	var head_idx := _skeleton.find_bone(first_person_head_bone)
	var eye_idx := _skeleton.find_bone(first_person_eye_bone)
	if head_idx < 0 or eye_idx < 0:
		return

	var head_rest := _skeleton.get_bone_global_rest(head_idx)
	var eye_rest := _skeleton.get_bone_global_rest(eye_idx)
	_eye_offset_in_head_space = head_rest.basis.inverse() * (eye_rest.origin - head_rest.origin)
	_has_cached_eye_offset = true


func _get_first_person_global_position() -> Vector3:
	if follow_head_bone_in_first_person and _skeleton:
		var head_idx := _skeleton.find_bone(first_person_head_bone)
		if head_idx >= 0:
			if not _has_cached_eye_offset:
				_cache_eye_offset()

			var head_pose := _skeleton.get_bone_global_pose(head_idx)
			var head_global := _skeleton.global_transform * head_pose
			var head_origin := head_global.origin
			var head_basis := head_global.basis.orthonormalized()

			if _has_cached_eye_offset:
				return head_origin + head_basis * (_eye_offset_in_head_space + head_camera_local_offset)

			var fallback_idx := _skeleton.find_bone(first_person_fallback_bone)
			if fallback_idx >= 0:
				var fb_pose := _skeleton.get_bone_global_pose(fallback_idx)
				return (_skeleton.global_transform * fb_pose).origin

			return head_origin

	if _first_person_anchor:
		return _first_person_anchor.global_position

	return to_global(Vector3(0.0, first_person_eye_height, 0.0))


func _process(delta: float) -> void:
	if not _spring_arm:
		return

	var target_blend: float = 1.0 if is_first_person else 0.0
	_fp_blend = lerpf(_fp_blend, target_blend, 1.0 - exp(-perspective_transition_speed * delta))
	if absf(_fp_blend - target_blend) < 0.001:
		_fp_blend = target_blend

	var tp_pivot: Vector3 = to_global(Vector3(0.0, third_person_height, 0.0))
	var fp_pos: Vector3 = _get_first_person_global_position()
	_spring_arm.global_position = tp_pivot.lerp(fp_pos, _fp_blend)

	_apply_axis_lock()

	_current_tp_length = lerpf(
		_current_tp_length, _target_distance, 1.0 - exp(-zoom_smooth_speed * delta)
	)
	var length: float = lerpf(_current_tp_length, first_person_distance, _fp_blend)
	_spring_arm.spring_length = maxf(0.0, length)

	var sprint_target: float = 1.0 if (_sprinting and not is_first_person) else 0.0
	_sprint_blend = lerpf(_sprint_blend, sprint_target, 1.0 - exp(-6.0 * delta))

	if _camera:
		var base_fov: float = lerpf(third_person_fov, first_person_fov, _fp_blend)
		_camera.fov = base_fov + sprint_fov_kick * _sprint_blend


func _unhandled_input(event: InputEvent) -> void:
	if not is_multiplayer_authority():
		return
	if _is_input_blocked():
		return

	if event.is_action_pressed("toggle_camera"):
		is_first_person = not is_first_person
		_apply_axis_lock()
		perspective_changed.emit(is_first_person)
		get_viewport().set_input_as_handled()
		return

	if event is InputEventMouseButton and event.pressed and not is_first_person:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_zoom(-zoom_step)
			get_viewport().set_input_as_handled()
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_zoom(zoom_step)
			get_viewport().set_input_as_handled()
		return

	if not (event is InputEventMouseMotion):
		return
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		return

	var mouse_event := event as InputEventMouseMotion
	_yaw = wrapf(_yaw - mouse_event.relative.x * mouse_sensitivity, -PI, PI)

	var pitch_delta: float = mouse_event.relative.y * mouse_sensitivity
	if invert_y:
		pitch_delta = -pitch_delta
	_pitch -= pitch_delta
	_apply_axis_lock()


func _is_input_blocked() -> bool:
	if _level_scene == null or not is_instance_valid(_level_scene):
		_level_scene = get_tree().get_current_scene()
	return (
		_level_scene != null
		and _level_scene.has_method("is_camera_input_blocked")
		and _level_scene.is_camera_input_blocked()
	)


func _zoom(delta_distance: float) -> void:
	_target_distance = clampf(_target_distance + delta_distance, min_zoom_distance, max_zoom_distance)


func _clamp_pitch_to_active_limits() -> void:
	var min_p: float
	var max_p: float
	if is_first_person:
		min_p = deg_to_rad(first_person_pitch_min_deg)
		max_p = deg_to_rad(first_person_pitch_max_deg)
	else:
		min_p = deg_to_rad(third_person_pitch_min_deg)
		max_p = deg_to_rad(third_person_pitch_max_deg)
	_pitch = clampf(_pitch, min_p, max_p)


func _apply_axis_lock() -> void:
	_clamp_pitch_to_active_limits()

	var tp_flip: float = PI if flip_third_person_yaw else 0.0
	var fp_flip: float = PI if flip_first_person_yaw else 0.0
	var active_flip: float = lerp_angle(tp_flip, fp_flip, _fp_blend)

	rotation = Vector3(0.0, wrapf(_yaw + active_flip, -PI, PI), 0.0)
	if _spring_arm:
		_spring_arm.rotation = Vector3(_pitch, 0.0, 0.0)
	if _camera:
		_camera.rotation = Vector3.ZERO
