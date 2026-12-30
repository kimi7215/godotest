class_name Body
extends Node3D

signal state_finished(state: StringName)

const LERP_VELOCITY: float = 0.15
const MIXAMO_PREFIX := "mixamorig_"

# Имена анимаций (пробелы внутри строк убраны!)
const STATE_TO_ANIM := {
	&"Idle": &"Body/idl",
	&"Run": &"Body/walking",
	&"Sprint": &"Body/walking",
	&"Jump": &"Body/idl",
	&"Jump2": &"Body/idl",
	&"Fall": &"Body/idl",
	&"Attack1": &"Body/idl",
	&"Emote2": &"Body/idl",
	&"CrouchIdle": &"Body/idl",
	&"CrouchFwd": &"Body/walking",
	&"SitEnter": &"Body/idl",
	&"SitIdle": &"Body/idl",
	&"SitExit": &"Body/idl",
	&"Lie": &"Body/idl",
}

const LOOP_ANIMS := [
	"Body/idl",
	"Body/walking",
]

const STATE_DURATION := {
	&"Attack1": 0.6,
	&"Emote2": 1.0,
	&"SitEnter": 0.5,
	&"SitExit": 0.5,
}

@export_category("Objects")
@export var _character: CharacterBody3D = null
@export var animation_player: AnimationPlayer = null
@export var _skeleton: Skeleton3D = null

@export_category("Head Look")
@export var head_bone_name: StringName = &"mixamorig_Head":
	set(value):
		head_bone_name = value
		_cache_head_rest()
@export var head_yaw_limit_deg: float = 90.0
@export var head_pitch_limit_deg: float = 80.0
@export_range(1.0, 30.0, 0.5) var head_turn_speed := 12.0
@export var invert_head_yaw := false
@export var invert_head_pitch := false

@export_category("Skin Retargeting")
@export var skin_rotation_y_rad: float = PI
@export var hide_skin_head_in_first_person: bool = true

var _current_state: StringName = &""
var _state_time_left: float = -1.0
var _head_bone_idx: int = -1
var _head_yaw := 0.0
var _head_pitch := 0.0
var _target_head_yaw := 0.0
var _target_head_pitch := 0.0
var _head_rest_basis := Basis.IDENTITY
var _head_rest_cached := false
var _head_hidden := false

var _default_model: Node3D = null
var _default_meshes: Array[MeshInstance3D] = []


func _ready() -> void:
	_cache_default_model()
	_cache_head_rest()
	if animation_player:
		animation_player.animation_finished.connect(_on_clip_finished)
	_apply_looping()
	_debug_print_anim_player()


func _apply_looping() -> void:
	if not animation_player:
		return
	for anim_name in LOOP_ANIMS:
		if animation_player.has_animation(anim_name):
			var anim := animation_player.get_animation(anim_name)
			if anim:
				anim.loop_mode = Animation.LOOP_LINEAR


func _on_clip_finished(_anim: StringName) -> void:
	state_finished.emit(_current_state)


func _cache_default_model() -> void:
	if _default_model != null:
		return
	for candidate in [&"XBot", &"MixamoModel", &"MannequinPack"]:
		var found := get_node_or_null(NodePath(candidate)) as Node3D
		if found != null:
			_default_model = found
			_default_meshes.clear()
			for m in found.find_children("*", "MeshInstance3D", true, false):
				_default_meshes.append(m as MeshInstance3D)
			return


func _set_default_meshes_visible(v: bool) -> void:
	if _default_model:
		_default_model.visible = true
	for mi in _default_meshes:
		if is_instance_valid(mi):
			mi.visible = v


func setup_skeleton(skel: Skeleton3D) -> void:
	if skel == null:
		return
	_skeleton = skel
	_cache_head_rest()


func _cache_head_rest() -> void:
	_head_rest_cached = false
	_head_bone_idx = -1
	if not _skeleton:
		return
	var idx := _skeleton.find_bone(head_bone_name)
	if idx < 0:
		idx = _skeleton.find_bone(&"mixamorig_Head")
	if idx < 0:
		idx = _skeleton.find_bone(&"Head")
	if idx >= 0:
		_head_bone_idx = idx
		_head_rest_basis = _skeleton.get_bone_rest(idx).basis
		_head_rest_cached = true


func set_head_hidden(hidden: bool) -> void:
	_head_hidden = hidden
	_apply_head_pose()


func set_head_look(look_yaw_global: float, look_pitch_global: float, body_yaw_global: float) -> void:
	var delta_yaw := wrapf(look_yaw_global - body_yaw_global, -PI, PI)
	_target_head_yaw = clampf(delta_yaw, -deg_to_rad(head_yaw_limit_deg), deg_to_rad(head_yaw_limit_deg))
	_target_head_pitch = clampf(look_pitch_global, -deg_to_rad(head_pitch_limit_deg), deg_to_rad(head_pitch_limit_deg))


func _process(delta: float) -> void:
	# Обработка поворота головы
	if _skeleton and _head_bone_idx >= 0:
		var t := 1.0 - exp(-head_turn_speed * delta)
		_head_yaw = lerp_angle(_head_yaw, _target_head_yaw, t)
		_head_pitch = lerpf(_head_pitch, _target_head_pitch, t)
		_apply_head_pose()

	# Таймер для состояний с зацикленными клипами
	if _state_time_left > 0.0:
		_state_time_left -= delta
		if _state_time_left <= 0.0:
			_state_time_left = -1.0
			state_finished.emit(_current_state)


func _apply_head_pose() -> void:
	if not _skeleton or _head_bone_idx < 0:
		return
	var pitch := -_head_pitch if invert_head_pitch else _head_pitch
	var yaw := -_head_yaw if invert_head_yaw else _head_yaw
	var look_basis := Basis.from_euler(Vector3(pitch, yaw, 0.0))
	var final_basis := (_head_rest_basis * look_basis) if _head_rest_cached else look_basis
	if _head_hidden:
		final_basis = final_basis.scaled(Vector3(0.001, 0.001, 0.001))
	var pose := _skeleton.get_bone_pose(_head_bone_idx)
	pose.basis = final_basis
	_skeleton.set_bone_pose(_head_bone_idx, pose)


func apply_rotation(_velocity: Vector3) -> void:
	rotation.y = lerp_angle(rotation.y, atan2(-_velocity.x, -_velocity.z), LERP_VELOCITY)


func get_movement_animation(_velocity: Vector3) -> StringName:
	if not _character.is_on_floor():
		if _velocity.y < 0:
			return &"Fall"
		if _current_state == &"Jump2":
			return &"Jump2"
		return &"Jump"
	if _velocity:
		if _character._is_running() and _character.is_on_floor():
			return &"Sprint"
		return &"Run"
	return &"Idle"


func play_animation_state(state: StringName, restart: bool = false) -> void:
	if not animation_player:
		push_warning("Body: animation_player не назначен")
		return
	var anim_name: StringName = STATE_TO_ANIM.get(state, state)
	if not animation_player.has_animation(anim_name):
		push_warning("Body: нет анимации " + str(anim_name))
		return
	if not restart and _current_state == state and animation_player.is_playing():
		return
	_current_state = state
	animation_player.play(anim_name)
	_state_time_left = STATE_DURATION.get(state, -1.0)


func set_skin_model(scene: Node3D) -> void:
	if scene == null:
		return
	var start_vrm := get_node_or_null("../Chika Fujiwara") as Node3D
	if start_vrm == null:
		start_vrm = get_parent().get_node_or_null("Chika Fujiwara") as Node3D
	if start_vrm:
		start_vrm.visible = false
	var old := get_node_or_null("LoadedSkin")
	if old:
		old.queue_free()
	scene.name = "LoadedSkin"
	add_child(scene)
	if start_vrm:
		scene.transform = start_vrm.transform
	scene.visible = true
	print("LoadedSkin добавлен: ", scene.get_path())

func _debug_print_anim_player() -> void:
	print("--- Body: AnimationPlayer ---")
	if animation_player:
		print("  node=", animation_player.get_path())
		print("  libraries=", animation_player.get_animation_library_list())
		var anims := animation_player.get_animation_list()
		print("  animations count=", anims.size())
		var limit: int = mini(40, anims.size())
		for i in range(limit):
			print("    anim[%d]=%s" % [i, str(anims[i])])
	else:
		push_warning("Body: animation_player == null")
