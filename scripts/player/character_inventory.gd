class_name CharacterInventory
extends RefCounted

var _character: Character
var player_inventory: PlayerInventory


func _init(character: Character) -> void:
	_character = character


func ensure_inventory() -> void:
	if not player_inventory:
		player_inventory = PlayerInventory.new()


func get_inventory() -> PlayerInventory:
	return player_inventory


func add_starting_items() -> void:
	if not player_inventory:
		return
	var backpack := ItemDatabase.get_item("backpack")
	if backpack:
		player_inventory.add_item(backpack, 1)
	var starting_item_ids: Array[String] = [
		"fedora", "headphones", "pirate_hat", "sheriff_hat", "sombrero", "wizard_hat",
		"sword", "sword_big", "axe", "chicken_leg", "bone", "chalice"
	]
	for item_id in starting_item_ids:
		var item = ItemDatabase.get_item(item_id)
		if item:
			player_inventory.add_item(item, 1)


func request_add_single_item(item_id: String) -> bool:
	if not _character.multiplayer.is_server():
		return false
	if player_inventory == null:
		return false
	var item = ItemDatabase.get_item(item_id)
	if not item:
		push_warning("Item not found: " + item_id)
		return false
	var remaining = player_inventory.add_item(item, 1)
	if remaining == 0:
		_character._sync_inventory_to_owner()
		return true
	return false
