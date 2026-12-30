class_name CharacterNetwork
extends RefCounted

var _character: Character

func _init(character: Character) -> void:
	_character = character

@rpc("any_peer", "call_local", "reliable")
func sync_inventory_to_owner(inventory_data: Dictionary):
	var sender_id = _character.multiplayer.get_remote_sender_id()
	if sender_id != 1 and not (sender_id == 0 and _character.multiplayer.is_server()):
		return
	if not _character.is_multiplayer_authority():
		return
	_character._inv.ensure_inventory()
	_character._inv.player_inventory.from_dict(inventory_data)
	var level_scene = _character.get_tree().get_current_scene()
	if (
		level_scene
		and _character.get_multiplayer_authority() == _character.multiplayer.get_unique_id()
		and level_scene.has_method("update_local_inventory_display")
	):
		level_scene.update_local_inventory_display()

@rpc("any_peer", "call_local", "reliable")
func request_move_item(from_slot: int, to_slot: int, quantity: int = -1):
	if not _character.multiplayer.is_server():
		return
	if not _character._is_owner_request():
		return
	var inv = _character._inv.player_inventory
	if not inv:
		return
	if not inv.is_slot_active(from_slot) or not inv.is_slot_active(to_slot):
		return
	var success = false
	if quantity == -1:
		success = inv.move_item(from_slot, to_slot)
		if not success:
			success = inv.swap_items(from_slot, to_slot)
	else:
		success = inv.move_item(from_slot, to_slot, quantity)
	if success:
		_character._sync_inventory_to_owner()

@rpc("any_peer", "call_local", "reliable")
func request_add_item(item_id: String, quantity: int = 1):
	if not _character.multiplayer.is_server():
		return
	var requesting_client = _character.multiplayer.get_remote_sender_id()
	var is_local_server_call = requesting_client == 0 and _character.multiplayer.get_unique_id() == 1
	if requesting_client != 1 and not is_local_server_call:
		return
	var inv = _character._inv.player_inventory
	if not inv or quantity <= 0:
		return
	var item = ItemDatabase.get_item(item_id)
	if not item:
		return
	var remaining = inv.add_item(item, quantity)
	if quantity - remaining > 0:
		_character._sync_inventory_to_owner()

@rpc("any_peer", "call_local", "reliable")
func request_remove_item(item_id: String, quantity: int = 1):
	if not _character.multiplayer.is_server() or not _character._is_owner_request():
		return
	var inv = _character._inv.player_inventory
	if not inv or quantity <= 0:
		return
	var removed = inv.remove_item(item_id, quantity)
	if removed > 0:
		_character._sync_inventory_to_owner()
