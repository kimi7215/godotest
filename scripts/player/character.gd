class_name Character
extends CharacterBody3D

enum SkinColor { BLUE, YELLOW, GREEN, RED }

const NORMAL_SPEED = 6.0
const SPRINT_SPEED = 10.0
const CROUCH_SPEED_MULTIPLIER := 0.5
const JUMP_VELOCITY = 7.5
const FALL_GRAVITY_MULTIPLIER = 1.6
const BASE_NICKNAME_HEIGHT := 2.0
const BODY_FOLLOW_THRESHOLD_DEG := 70.0
const BODY_FOLLOW_SPEED := 8.0
const SERVER_ANIMATION_REQUESTS_PER_SECOND := 10.0
const SERVER_ANIMATION_REQUEST_BURST := 6.0
const PICKUP_ANIMATION_DELAY_MSEC := 1000
const PICKUP_ANIMATION_WINDOW_MSEC := 2500
const PICKUP_REQUEST_COOLDOWN_MSEC := 1000
const PUSH_RPC_COOLDOWN_MSEC := 120

const ALLOWED_ANIMATION_STATES := {
	&"Idle": true, &"Run": true, &"Sprint": true, &"Jump": true, &"Jump2": true,
	&"Fall": true, &"Attack1": true, &"Emote2": true,
	&"CrouchIdle": true, &"CrouchFwd": true, &"SitEnter": true, &"SitIdle": true,
	&"SitExit": true, &"Lie": true
}

const HAT_NODES_BY_ITEM := {
	"fedora": "Fedora", "headphones": "Headphones", "pirate_hat": "PirateHat",
	"sheriff_hat": "SheriffHat", "sombrero": "Sombrero", "wizard_hat": "WizardHat"
}

const WEAPON_NODES_BY_ITEM := { "sword": "Sword", "sword_big": "SwordBig", "axe": "Axe" }

const BACKPACK_NODES_BY_ITEM := { "backpack": "Backpack" }

# Пути к экипировке (если узлов RobotArmature/Skeleton3D нет — экипировка не будет работать,
# но база будет работать)
const HEAD_EQUIPMENT_PATH := "GodotRobot3D/RobotArmature/Skeleton3D/HeadAttach/"
const HAND_EQUIPMENT_PATH := "GodotRobot3D/RobotArmature/Skeleton3D/LeftHandAttach/"
const BACK_EQUIPMENT_PATH := "GodotRobot3D/RobotArmature/Skeleton3D/BackAttach/"

const FIRST_PERSON_HIDDEN_BONES: Array[StringName] = [&"mixamorig_Head"]

# Путь к реальному скелету в твоей сцене
const SKELETON_PATH := "GodotRobot3D/XBot/Skeleton3D"
const ANIMATION_PLAYER_PATH := "GodotRobot3D/XBot/AnimationPlayer"

@export var skin_color: SkinColor = SkinColor.BLUE
@export_range(0.0, 1.0, 0.01) var nickname_clearance: float = 0.2
@export var _body: Node3D = null
@export var _spring_arm_offset: SpringArmCharacter = null

@export_category("Skin Colors")
@export var blue_texture: CompressedTexture2D
@export var yellow_texture: CompressedTexture2D
@export var green_texture: CompressedTexture2D
@export var red_texture: CompressedTexture2D

var _inv: CharacterInventory
var _net: CharacterNetwork
var gravity = ProjectSettings.get_setting("physics/3d/default_gravity")
var can_double_jump = true
var has_double_jumped = false
var is_attacking := false
var is_collecting := false
var is_crouching := false
var is_sitting := false
var is_lying := false
var _current_speed: float = NORMAL_SPEED
var _spawn_point = Vector3(0, 5, 0)
var _animation_sequence := 0
var _last_applied_animation_sequence := 0
var _last_requested_animation: StringName = &""
var _appearance_sync_requesters: Dictionary = {}
var _server_animation_request_tokens := SERVER_ANIMATION_REQUEST_BURST
var _last_server_animation_token_update_msec := 0
var _server_pickup_animation_started_msec := -1
var _last_server_pickup_request_msec := -PICKUP_REQUEST_COOLDOWN_MSEC
var _last_push_rpc_msec := -PUSH_RPC_COOLDOWN_MSEC
var _pickup_area_camera_yaw_offset := 0.0
var _equipped_hat_visual_id := ""
var _level_scene: Node = null
var _shared_skin_material: StandardMaterial3D = null

@onready var nickname: Label3D = $PlayerNick/Nickname
@onready var _bottom_mesh: MeshInstance3D = get_node_or_null("GodotRobot3D/RobotArmature/Skeleton3D/Bottom")
@onready var _chest_mesh: MeshInstance3D = get_node_or_null("GodotRobot3D/RobotArmature/Skeleton3D/Chest")
@onready var _face_mesh: MeshInstance3D = get_node_or_null("GodotRobot3D/RobotArmature/Skeleton3D/Face")
@onready var _limbs_head_mesh: MeshInstance3D = get_node_or_null("GodotRobot3D/RobotArmature/Skeleton3D/LimbsAndHead")
@onready var _skeleton: Skeleton3D = get_node_or_null(SKELETON_PATH)
@onready var _pickup_area: Area3D = $GodotRobot3D/InfrontArea3D
@onready var _first_person_hud: CanvasLayer = $FirstPersonHUD

func _enter_tree() -> void:
	set_multiplayer_authority(str(name).to_int())
	$SpringArmOffset/SpringArm3D/Camera3D.current = is_multiplayer_authority()
	if is_multiplayer_authority():
		add_to_group("local_player")
		
func _ready() -> void:
	_level_scene = get_tree().get_current_scene()
	_inv = CharacterInventory.new(self)
	_net = CharacterNetwork.new(self)
	if multiplayer.is_server():
		_inv.ensure_inventory()
		_inv.add_starting_items()
		call_deferred("_sync_equipment_appearance")
		if not is_multiplayer_authority():
			call_deferred("_sync_inventory_to_owner")
	set_player_skin(skin_color)

	# ИСПРАВЛЕНИЕ 1: слушаем signal state_finished у Body, а НЕ animation_finished у плеера.
	# Плеер шлёт имя КЛИПА ("mixamo_lib/punching"), а _on_animation_finished
	# матчит имя СОСТОЯНИЯ ("Attack1") — из-за этого атака/подбор/сидение залипали.
	# Body сам шлёт имя состояния (по финишу клипа или по таймеру для зацикленных).
	if _body and _body.has_signal("state_finished"):
		_body.state_finished.connect(_on_animation_finished)
	else:
		push_warning("Character: у Body нет сигнала state_finished — состояния будут залипать")

	if _spring_arm_offset and _skeleton and _spring_arm_offset.has_method("set_skeleton"):
		_spring_arm_offset.set_skeleton(_skeleton)
	if _body:
		if _body.has_method("setup_skeleton"):
			_body.setup_skeleton(_skeleton)
		_body.play_animation_state(&"Idle")
	nickname.visible = true
	_set_nickname_height(BASE_NICKNAME_HEIGHT)
	call_deferred("_update_nickname_height")
	if not multiplayer.is_server():
		call_deferred("_request_equipment_appearance")
	if is_multiplayer_authority() and _spring_arm_offset:
		_pickup_area_camera_yaw_offset = wrapf(
			_pickup_area.global_rotation.y - _spring_arm_offset.global_rotation.y, -PI, PI
		)
		_spring_arm_offset.perspective_changed.connect(_on_camera_perspective_changed)
		_on_camera_perspective_changed(_spring_arm_offset.is_first_person)
	if has_node("/root/SkinManager"):
		var skin_manager := get_node("/root/SkinManager")
		if not skin_manager.skin_ready.is_connected(_on_skin_ready):
			skin_manager.skin_ready.connect(_on_skin_ready)
		if not skin_manager.skin_failed.is_connected(_on_skin_failed):
			skin_manager.skin_failed.connect(_on_skin_failed)
		# ИСПРАВЛЕНИЕ 2: возвращаем восстановление последнего скина после перезапуска/респавна
		if skin_manager.has_method("apply_last_skin_to"):
			skin_manager.apply_last_skin_to(self)
	else:
		push_warning("SkinManager autoload not found")
		
func _get_level_scene() -> Node:
	if _level_scene == null or not is_instance_valid(_level_scene):
		_level_scene = get_tree().get_current_scene()
	return _level_scene

func _update_first_person_hud() -> void:
	if not _first_person_hud:
		return
	if not is_multiplayer_authority():
		_first_person_hud.visible = false
		return
	var first_person := _spring_arm_offset != null and _spring_arm_offset.is_first_person
	var camera_input_blocked := false
	var scene := _get_level_scene()
	if scene and scene.has_method("is_camera_input_blocked"):
		camera_input_blocked = scene.is_camera_input_blocked()
	_first_person_hud.visible = first_person and not camera_input_blocked and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED

func _on_camera_perspective_changed(first_person: bool) -> void:
	if not is_multiplayer_authority():
		return
	if _body:
		_body.visible = true
	if _bottom_mesh:
		_bottom_mesh.visible = not first_person
	if _chest_mesh:
		_chest_mesh.visible = not first_person
	if _face_mesh:
		_face_mesh.visible = not first_person
	if _limbs_head_mesh:
		_limbs_head_mesh.visible = true
	nickname.visible = not first_person
	_update_first_person_hud()
	if _body and _body.has_method("set_head_hidden"):
		_body.set_head_hidden(first_person)
	elif _skeleton:
		for bone_name in FIRST_PERSON_HIDDEN_BONES:
			var bone_index := _skeleton.find_bone(bone_name)
			if bone_index >= 0:
				_skeleton.set_bone_pose_scale(bone_index, Vector3.ZERO if first_person else Vector3.ONE)
	if first_person:
		_align_pickup_area_with_camera()
	else:
		_pickup_area.rotation = Vector3.ZERO
		call_deferred("_refresh_nickname_height_after_perspective_change")

func _refresh_nickname_height_after_perspective_change() -> void:
	if not is_multiplayer_authority() or _is_local_first_person():
		return
	var height := _calculate_nickname_height(_equipped_hat_visual_id)
	_set_nickname_height(height)
	nickname.visible = true
	if multiplayer.is_server():
		_broadcast_nickname_height(height)

func _align_pickup_area_with_camera() -> void:
	if not _spring_arm_offset or not _pickup_area:
		return
	var pickup_rotation := _pickup_area.global_rotation
	pickup_rotation.y = wrapf(_spring_arm_offset.global_rotation.y + _pickup_area_camera_yaw_offset, -PI, PI)
	_pickup_area.global_rotation = pickup_rotation

func _physics_process(delta: float) -> void:
	if not multiplayer.has_multiplayer_peer() or not is_multiplayer_authority():
		return
	var current_scene := _get_level_scene()
	var should_freeze = false
	if current_scene:
		if current_scene.has_method("is_gameplay_input_blocked") and current_scene.is_gameplay_input_blocked():
			should_freeze = true
		elif current_scene.has_method("is_chat_visible") and current_scene.is_chat_visible():
			should_freeze = true
		elif current_scene.has_method("is_inventory_visible") and current_scene.is_inventory_visible():
			should_freeze = true
	if is_attacking or is_collecting:
		velocity.x = 0
		velocity.z = 0
		_apply_gravity(delta)
		move_and_slide()
		return
	if should_freeze:
		_freeze()
		_apply_gravity(delta)
		move_and_slide()
		_request_animation(_body.get_movement_animation(velocity) if _body else &"Idle")
		return
	if Input.is_action_just_pressed("crouch") and is_on_floor() and not is_sitting and not is_lying:
		is_crouching = not is_crouching
		_request_animation(&"CrouchIdle" if is_crouching else &"Idle", true)
	if Input.is_action_just_pressed("sit") and is_on_floor() and not is_attacking and not is_collecting:
		if not is_sitting and not is_lying:
			is_sitting = true
			is_crouching = false
			_request_animation(&"SitEnter", true)
		elif is_sitting:
			_request_animation(&"SitExit", true)
			is_sitting = false
	if Input.is_action_just_pressed("lie") and is_on_floor() and not is_attacking and not is_collecting:
		is_lying = not is_lying
		if is_lying:
			is_sitting = false
			is_crouching = false
			_request_animation(&"Lie", true)
		else:
			_request_animation(&"Idle", true)
	if is_sitting or is_lying:
		velocity.x = 0
		velocity.z = 0
		_apply_gravity(delta)
		move_and_slide()
		return
	if Input.is_action_just_pressed("pickup") and is_on_floor() and _has_collectible_item_in_front():
		is_collecting = true
		_request_animation(&"Emote2", true)
		return
	if Input.is_action_just_pressed("attack") and is_on_floor():
		_start_attack()
		return
	if is_on_floor():
		can_double_jump = true
		has_double_jumped = false
		if Input.is_action_just_pressed("jump"):
			velocity.y = JUMP_VELOCITY
			can_double_jump = true
			_request_animation(&"Jump", true)
	else:
		_apply_gravity(delta)
		if can_double_jump and not has_double_jumped and Input.is_action_just_pressed("jump"):
			velocity.y = JUMP_VELOCITY
			has_double_jumped = true
			can_double_jump = false
			_request_animation(&"Jump2", true)
	_move()
	var collided = move_and_slide()
	if collided:
		_push_collided_items()
	if is_crouching and is_on_floor():
		_request_animation(&"CrouchFwd" if velocity.length() > 0.1 else &"CrouchIdle")
	else:
		_request_animation(_body.get_movement_animation(velocity) if _body else &"Idle")

func _process(delta: float) -> void:
	if not multiplayer.has_multiplayer_peer() or not is_multiplayer_authority():
		return
	var first_person := _spring_arm_offset != null and _spring_arm_offset.is_first_person
	if first_person:
		_align_pickup_area_with_camera()
	_update_first_person_hud()
	_check_out_of_bounds()
	if _spring_arm_offset:
		var sprinting := (
			not first_person
			and is_on_floor()
			and velocity.length() > 0.5
			and Input.is_action_pressed("shift")
			and not is_crouching
		)
		if _spring_arm_offset.has_method("set_sprinting"):
			_spring_arm_offset.set_sprinting(sprinting)
	if _spring_arm_offset and _body:
		var look_yaw: float = _spring_arm_offset.get_look_yaw()
		var look_pitch: float = _spring_arm_offset.get_look_pitch()
		var body_yaw: float = _body.global_rotation.y
		if first_person:
			var delta_yaw: float = wrapf(look_yaw - body_yaw, -PI, PI)
			if absf(delta_yaw) > deg_to_rad(BODY_FOLLOW_THRESHOLD_DEG):
				var target_yaw: float = look_yaw - signf(delta_yaw) * deg_to_rad(BODY_FOLLOW_THRESHOLD_DEG)
				var t: float = 1.0 - exp(-BODY_FOLLOW_SPEED * delta)
				_body.global_rotation.y = lerp_angle(_body.global_rotation.y, target_yaw, t)
			if _body.has_method("set_head_look"):
				_body.set_head_look(look_yaw, look_pitch, _body.global_rotation.y)
		else:
			if _body.has_method("set_head_look"):
				_body.set_head_look(body_yaw, 0.0, body_yaw)

func _apply_gravity(delta: float) -> void:
	if is_on_floor():
		return
	var gravity_multiplier = FALL_GRAVITY_MULTIPLIER if velocity.y < 0 else 1.0
	velocity.y -= gravity * gravity_multiplier * delta

func _start_attack() -> void:
	if is_attacking or is_collecting or not is_on_floor():
		return
	is_attacking = true
	velocity.x = 0
	velocity.z = 0
	_request_animation(&"Attack1", true)

func _on_animation_finished(animation_name: StringName) -> void:
	match animation_name:
		&"Attack1":
			is_attacking = false
		&"Emote2":
			is_collecting = false
		&"SitEnter":
			if is_sitting:
				_request_animation(&"SitIdle", true)
		&"SitExit":
			is_sitting = false
			_request_animation(&"Idle", true)

func _request_animation(state: StringName, restart: bool = false) -> void:
	if not ALLOWED_ANIMATION_STATES.has(state):
		return
	if not restart and _last_requested_animation == state:
		return
	_last_requested_animation = state
	if _body:
		_body.play_animation_state(state, restart)
	if multiplayer.is_server():
		request_animation_state(state)
	else:
		request_animation_state.rpc_id(1, state)

@rpc("any_peer", "call_local", "reliable")
func request_animation_state(state: StringName) -> void:
	if not multiplayer.is_server() or not _is_owner_request():
		return
	if not ALLOWED_ANIMATION_STATES.has(state):
		return
	if not _server_consume_animation_request_token():
		return
	if state == &"Emote2":
		if not _is_grounded_on_server() or not _has_collectible_item_in_front():
			return
		_server_pickup_animation_started_msec = Time.get_ticks_msec()
	else:
		_server_pickup_animation_started_msec = -1
	_server_publish_animation(state)

func _server_consume_animation_request_token() -> bool:
	var now := Time.get_ticks_msec()
	if _last_server_animation_token_update_msec == 0:
		_last_server_animation_token_update_msec = now
	else:
		var elapsed_seconds := (now - _last_server_animation_token_update_msec) / 1000.0
		_server_animation_request_tokens = minf(
			SERVER_ANIMATION_REQUEST_BURST,
			_server_animation_request_tokens + elapsed_seconds * SERVER_ANIMATION_REQUESTS_PER_SECOND
		)
		_last_server_animation_token_update_msec = now
	if _server_animation_request_tokens < 1.0:
		return false
	_server_animation_request_tokens -= 1.0
	return true

func _server_publish_animation(state: StringName) -> void:
	if not multiplayer.is_server():
		return
	_animation_sequence += 1
	sync_animation_state.rpc(state, _animation_sequence)
	sync_animation_state(state, _animation_sequence)

@rpc("any_peer", "call_local", "reliable")
func sync_animation_state(state: StringName, sequence: int) -> void:
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id != 1 and not (sender_id == 0 and multiplayer.is_server()):
		return
	if sequence <= _last_applied_animation_sequence:
		return
	_last_applied_animation_sequence = sequence
	if not ALLOWED_ANIMATION_STATES.has(state):
		return
	if is_multiplayer_authority():
		return
	if _body:
		_body.play_animation_state(state, true)

func _push_collided_items() -> void:
	var now := Time.get_ticks_msec()
	if now - _last_push_rpc_msec < PUSH_RPC_COOLDOWN_MSEC:
		return
	for i in get_slide_collision_count():
		var c := get_slide_collision(i)
		if c.get_collider() is RigidBody3D:
			_last_push_rpc_msec = now
			apply_force_to_server_object.rpc_id(1, c.get_collider().name, -c.get_normal())
			return

func _freeze() -> void:
	velocity.x = 0
	velocity.z = 0
	_current_speed = 0.0
	_request_animation(&"Idle")

func _move() -> void:
	var input_direction: Vector2 = Vector2.ZERO
	if is_multiplayer_authority():
		input_direction = Input.get_vector("move_left", "move_right", "move_forward", "move_backward")
	var direction: Vector3 = transform.basis * Vector3(input_direction.x, 0, input_direction.y).normalized()
	_current_speed = SPRINT_SPEED if _is_running() else NORMAL_SPEED
	if _spring_arm_offset:
		direction = direction.rotated(Vector3.UP, _spring_arm_offset.rotation.y)
	if direction:
		var speed := _current_speed
		if is_crouching:
			speed *= CROUCH_SPEED_MULTIPLIER
		velocity.x = direction.x * speed
		velocity.z = direction.z * speed
		if _body and not (_spring_arm_offset and _spring_arm_offset.is_first_person):
			_body.apply_rotation(velocity)
		return
	velocity.x = move_toward(velocity.x, 0, _current_speed)
	velocity.z = move_toward(velocity.z, 0, _current_speed)

func _is_running() -> bool:
	return Input.is_action_pressed("shift")

func _check_out_of_bounds() -> void:
	if global_transform.origin.y < -15.0:
		global_transform.origin = _spawn_point
		velocity = Vector3.ZERO

func _get_texture_from_name(color: SkinColor) -> CompressedTexture2D:
	match color:
		SkinColor.BLUE: return blue_texture
		SkinColor.GREEN: return green_texture
		SkinColor.RED: return red_texture
		SkinColor.YELLOW: return yellow_texture
		_: return blue_texture

func set_player_skin(skin_name: SkinColor) -> void:
	var texture := _get_texture_from_name(skin_name)
	if texture == null:
		return
	if _shared_skin_material == null:
		_shared_skin_material = StandardMaterial3D.new()
		_shared_skin_material.albedo_texture = texture
	for mesh_instance in [_bottom_mesh, _chest_mesh, _face_mesh, _limbs_head_mesh]:
		if mesh_instance:
			mesh_instance.set_surface_override_material(0, _shared_skin_material)

func get_inventory() -> PlayerInventory:
	return _inv.get_inventory() if _inv else null

func _sync_inventory_to_owner() -> void:
	if not multiplayer.is_server():
		return
	var inv := get_inventory()
	if not inv:
		return
	var owner_id := get_multiplayer_authority()
	if owner_id == 1:
		_net.sync_inventory_to_owner(inv.to_dict())
	else:
		_net.sync_inventory_to_owner.rpc_id(owner_id, inv.to_dict())

func request_add_single_item(item_id: String) -> bool:
	if not multiplayer.is_server():
		return false
	return _inv.request_add_single_item(item_id)

@rpc("authority", "call_local", "reliable")
func add_world_item(scene_path: String, player_position: Vector3) -> void:
	var item_container := get_node_or_null("/root/Level/Environment/ItemContainer")
	if not item_container:
		return
	if scene_path.is_empty() or not ResourceLoader.exists(scene_path):
		return
	var packed_scene := load(scene_path) as PackedScene
	if not packed_scene:
		return
	var instance_item := packed_scene.instantiate() as Node3D
	if not instance_item:
		return
	item_container.add_child(instance_item, true)
	instance_item.global_position = player_position

@rpc("any_peer", "call_local", "reliable")
func request_equip_item(from_slot: int, item_type: Item.ItemType) -> void:
	if not multiplayer.is_server() or not _is_owner_request():
		return
	var inv := get_inventory()
	if not inv or not inv.is_slot_active(from_slot):
		return
	if item_type != Item.ItemType.WEAPON and item_type != Item.ItemType.HAT and item_type != Item.ItemType.BACKPACK:
		return
	if inv.equip_from_slot(from_slot, item_type):
		_sync_inventory_to_owner()
		_sync_equipment_appearance()

@rpc("any_peer", "call_local", "reliable")
func request_unequip_item(item_type: Item.ItemType, destination_slot: int = -1) -> void:
	if not multiplayer.is_server() or not _is_owner_request():
		return
	var inv := get_inventory()
	if not inv:
		return
	if item_type != Item.ItemType.WEAPON and item_type != Item.ItemType.HAT and item_type != Item.ItemType.BACKPACK:
		return
	if destination_slot < -1 or destination_slot >= PlayerInventory.MAX_INVENTORY_SIZE:
		return
	if destination_slot >= 0 and not inv.is_slot_active(destination_slot):
		return
	if inv.unequip_to_slot(item_type, destination_slot):
		_sync_inventory_to_owner()
		_sync_equipment_appearance()

func _is_owner_request() -> bool:
	var sender := multiplayer.get_remote_sender_id()
	return sender == get_multiplayer_authority() or (sender == 0 and multiplayer.is_server())

func _sync_equipment_appearance() -> void:
	if not multiplayer.is_server():
		return
	var inv := get_inventory()
	if not inv:
		return
	var weapon_id: String = inv.equipped_weapon.item_id
	var hat_id: String = inv.equipped_hat.item_id
	var backpack_id: String = inv.equipped_backpack.item_id
	var nickname_height: float = _calculate_nickname_height(hat_id)
	_broadcast_nickname_height(nickname_height)
	sync_equipment_appearance.rpc(weapon_id, hat_id, backpack_id)
	sync_equipment_appearance(weapon_id, hat_id, backpack_id)

func _request_equipment_appearance() -> void:
	if multiplayer.is_server() or not multiplayer.has_multiplayer_peer():
		return
	request_equipment_appearance.rpc_id(1)

@rpc("any_peer", "reliable")
func request_equipment_appearance() -> void:
	if not multiplayer.is_server():
		return
	var requester_id := multiplayer.get_remote_sender_id()
	if requester_id <= 0 or _appearance_sync_requesters.has(requester_id):
		return
	_appearance_sync_requesters[requester_id] = true
	_sync_equipment_appearance_to_peer(requester_id)

func _sync_equipment_appearance_to_peer(peer_id: int) -> void:
	if not multiplayer.is_server() or peer_id <= 0:
		return
	var inv := get_inventory()
	if not inv:
		return
	sync_equipment_appearance.rpc_id(peer_id, inv.equipped_weapon.item_id, inv.equipped_hat.item_id, inv.equipped_backpack.item_id)

@rpc("any_peer", "reliable")
func sync_equipment_appearance(weapon_id: String, hat_id: String, backpack_id: String) -> void:
	var sender := multiplayer.get_remote_sender_id()
	if sender != 1 and not (sender == 0 and multiplayer.is_server()):
		return
	_set_equipment_visibility(weapon_id, hat_id, backpack_id)

func _set_equipment_visibility(weapon_id: String, hat_id: String, backpack_id: String) -> void:
	_equipped_hat_visual_id = hat_id
	_set_equipment_nodes_visibility(HEAD_EQUIPMENT_PATH, HAT_NODES_BY_ITEM, hat_id)
	_set_equipment_nodes_visibility(HAND_EQUIPMENT_PATH, WEAPON_NODES_BY_ITEM, weapon_id)
	_set_equipment_nodes_visibility(BACK_EQUIPMENT_PATH, BACKPACK_NODES_BY_ITEM, backpack_id)

func _set_equipment_nodes_visibility(parent_path: String, nodes_by_item: Dictionary, equipped_item_id: String) -> void:
	for item_id in nodes_by_item:
		var equipment := get_node_or_null(parent_path + str(nodes_by_item[item_id])) as Node3D
		if equipment:
			equipment.visible = item_id == equipped_item_id

func _broadcast_nickname_height(height: float) -> void:
	if not multiplayer.is_server():
		return
	var level_scene := _get_level_scene()
	if level_scene and level_scene.has_method("register_player_nickname_height"):
		level_scene.register_player_nickname_height(get_multiplayer_authority(), height)

func _update_nickname_height(hat_id: String = "") -> void:
	if not nickname:
		return
	nickname.visible = not _is_local_first_person()
	_set_nickname_height(_calculate_nickname_height(hat_id))

func _calculate_nickname_height(hat_id: String) -> float:
	var target_height := BASE_NICKNAME_HEIGHT
	var equipped_hat := _get_hat_node(hat_id)
	if equipped_hat:
		var hat_top := _get_visual_top(equipped_hat)
		if hat_top > -INF and hat_top < INF:
			target_height = max(BASE_NICKNAME_HEIGHT, hat_top + nickname_clearance)
	return target_height

func _set_nickname_height(height: float) -> void:
	if not nickname:
		return
	var nickname_position := nickname.position
	nickname_position.y = height
	nickname.position = nickname_position

func apply_synced_nickname_height(height: float) -> void:
	if not nickname:
		return
	nickname.visible = not _is_local_first_person()
	if height > -INF and height < INF:
		_set_nickname_height(maxf(BASE_NICKNAME_HEIGHT, height))
	else:
		_set_nickname_height(BASE_NICKNAME_HEIGHT)

func _is_local_first_person() -> bool:
	return is_multiplayer_authority() and _spring_arm_offset != null and _spring_arm_offset.is_first_person

func get_current_nickname_height() -> float:
	return nickname.position.y if nickname else BASE_NICKNAME_HEIGHT

func _get_hat_node(hat_id: String) -> Node3D:
	if HAT_NODES_BY_ITEM.has(hat_id):
		var requested_hat := get_node_or_null(HEAD_EQUIPMENT_PATH + str(HAT_NODES_BY_ITEM[hat_id])) as Node3D
		if requested_hat:
			return requested_hat
	return null

func _get_visual_top(root: Node3D) -> float:
	var visual_top := -INF
	if root is MeshInstance3D:
		visual_top = _get_mesh_top(root as MeshInstance3D)
	for child in root.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := child as MeshInstance3D
		if mesh_instance:
			visual_top = max(visual_top, _get_mesh_top(mesh_instance))
	return visual_top

func _get_mesh_top(mesh_instance: MeshInstance3D) -> float:
	var visual_top := -INF
	var mesh_bounds := mesh_instance.get_aabb()
	for endpoint_index in range(8):
		var endpoint_global := mesh_instance.to_global(mesh_bounds.get_endpoint(endpoint_index))
		visual_top = max(visual_top, to_local(endpoint_global).y)
	return visual_top

func pickup() -> void:
	if multiplayer.is_server():
		request_pickup()
	else:
		request_pickup.rpc_id(1)

@rpc("any_peer", "call_local", "reliable")
func request_pickup() -> void:
	if not multiplayer.is_server() or not _is_owner_request():
		return
	var now := Time.get_ticks_msec()
	if now - _last_server_pickup_request_msec < PICKUP_REQUEST_COOLDOWN_MSEC:
		return
	_last_server_pickup_request_msec = now
	var animation_elapsed := now - _server_pickup_animation_started_msec
	if (
		_server_pickup_animation_started_msec < 0
		or animation_elapsed < PICKUP_ANIMATION_DELAY_MSEC
		or animation_elapsed > PICKUP_ANIMATION_WINDOW_MSEC
	):
		return
	if not _is_grounded_on_server() or not _has_collectible_item_in_front():
		return
	_server_pickup_animation_started_msec = -1
	_server_pickup()

func _server_pickup() -> void:
	for item in _get_collectible_items_in_front():
		var result := request_add_single_item(item.item_id)
		if result and item.is_inside_tree():
			item.queue_free()

func _has_collectible_item_in_front() -> bool:
	return not _get_collectible_items_in_front().is_empty()

func _get_collectible_items_in_front() -> Array[ItemRigidBody3D]:
	var collectible_items: Array[ItemRigidBody3D] = []
	var pickup_area := get_node_or_null("GodotRobot3D/InfrontArea3D") as Area3D
	if not pickup_area:
		return collectible_items
	for body in pickup_area.get_overlapping_bodies():
		var item := body as ItemRigidBody3D
		if item and not item.item_id.is_empty() and ItemDatabase.get_item(item.item_id):
			collectible_items.append(item)
	return collectible_items

@rpc("any_peer", "call_local", "reliable")
func apply_force_to_server_object(object_name: String, normal: Vector3) -> void:
	var object_node := get_node_or_null("/root/Level/Environment/ItemContainer")
	if object_node:
		for n in object_node.get_children():
			if n.name == object_name and n is RigidBody3D:
				n.apply_force(normal * 100)

func _is_grounded_on_server() -> bool:
	if not multiplayer.is_server() or not is_inside_tree():
		return false
	var query := PhysicsRayQueryParameters3D.new()
	query.from = global_position + Vector3.UP * 0.15
	query.to = global_position + Vector3.DOWN * 0.3
	query.collision_mask = 2
	query.exclude = [get_rid()]
	query.collide_with_areas = false
	return not get_world_3d().direct_space_state.intersect_ray(query).is_empty()

func _on_skin_ready(_url: String, scene: Node3D) -> void:
	if not is_multiplayer_authority():
		return
	if _body and _body.has_method("set_skin_model"):
		_body.set_skin_model(scene)

func _on_skin_failed(_url: String, reason: String) -> void:
	push_warning("Skin load failed: " + reason)

func apply_skin_scene(scene: Node3D) -> void:
	if _body and _body.has_method("set_skin_model"):
		_body.set_skin_model(scene)
