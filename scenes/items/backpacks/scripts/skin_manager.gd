extends Node

signal skin_ready(url: String, scene: Node3D)
signal skin_failed(url: String, reason: String)

const CACHE_DIR := "user://skins/"
const MAX_SIZE_BYTES: int = 60 * 1024 * 1024
const LAST_SKIN_META_PATH := "user://skins/last_skin.cfg"

var _http: HTTPRequest
var _active_url: String = ""
var _active_key: String = ""
var _active_cache_path: String = ""
var _last_url: String = ""
var _last_scene: PackedScene = null


func _ready() -> void:
	_ensure_cache_dir()
	_cleanup_invalid_cached_files()
	_load_last_skin_meta()

	_http = HTTPRequest.new()
	_http.name = "SkinHTTPRequest"
	_http.timeout = 30.0
	_http.request_completed.connect(_on_request_completed)
	add_child(_http)


func _ensure_cache_dir() -> void:
	if not DirAccess.dir_exists_absolute(CACHE_DIR):
		var err := DirAccess.make_dir_recursive_absolute(CACHE_DIR)
		if err != OK:
			push_warning("SkinManager: не удалось создать директорию кэша: " + str(err))


func normalize_url(raw_url: String) -> String:
	var url := raw_url.strip_edges()
	if url.is_empty():
		return ""
	var file_id := _extract_google_drive_id(url)
	if not file_id.is_empty():
		return "https://drive.google.com/uc?export=download&id=" + file_id
	return url


func _extract_google_drive_id(url: String) -> String:
	if "drive.google.com" not in url and "docs.google.com" not in url:
		return ""
	var d_marker := "/file/d/"
	var d_pos := url.find(d_marker)
	if d_pos != -1:
		var start := d_pos + d_marker.length()
		var end := start
		while end < url.length() and url[end] != "/" and url[end] != "?" and url[end] != "&":
			end += 1
		if end > start:
			return url.substr(start, end - start)
	var id_marker := "id="
	var id_pos := url.find(id_marker)
	if id_pos != -1:
		var start := id_pos + id_marker.length()
		var end := start
		while end < url.length() and url[end] != "&" and end < url.length() and url[end] != "#":
			end += 1
		if end > start:
			return url.substr(start, end - start)
	return ""


func _make_cache_key(normalized_url: String, sha256: String = "") -> String:
	var base := normalized_url if sha256.is_empty() else (normalized_url + "|" + sha256.strip_edges())
	return base.sha256_text()


func _has_valid_model_header(file_path: String) -> bool:
	if not FileAccess.file_exists(file_path):
		return false
	var file := FileAccess.open(file_path, FileAccess.READ)
	if file == null:
		return false
	var length := file.get_length()
	if length < 4:
		file.close()
		return false
	if length > MAX_SIZE_BYTES:
		file.close()
		return false
	var header := file.get_buffer(4)
	file.close()
	if header.size() < 4:
		return false
	var is_gltf_binary := (
		header[0] == 0x67
		and header[1] == 0x6C
		and header[2] == 0x54
		and header[3] == 0x46
	)
	var is_json_start := header[0] == 0x7B
	return is_gltf_binary or is_json_start


func _cleanup_invalid_cached_files() -> void:
	var dir := DirAccess.open(CACHE_DIR)
	if dir == null:
		return
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while not file_name.is_empty():
		if not dir.current_is_dir() and file_name.ends_with(".vrm"):
			var full_path := CACHE_DIR.path_join(file_name)
			if not _has_valid_model_header(full_path):
				DirAccess.remove_absolute(full_path)
		file_name = dir.get_next()
	dir.list_dir_end()


func get_skin(url: String, sha256: String = "") -> void:
	var normalized := normalize_url(url)
	if normalized.is_empty():
		_fail(url, "Пустая ссылка на скин")
		return
	if not (normalized.begins_with("https://") or normalized.begins_with("http://")):
		_fail(url, "Поддерживаются только HTTP/HTTPS ссылки")
		return
	_ensure_cache_dir()
	var key := _make_cache_key(normalized, sha256)
	var cache_path := CACHE_DIR.path_join(key + ".vrm")
	if FileAccess.file_exists(cache_path):
		if _has_valid_model_header(cache_path):
			_last_url = url
			_save_last_skin_meta(url)
			_load_vrm(url, cache_path)
			return
		else:
			DirAccess.remove_absolute(cache_path)
	if _http.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		_fail(url, "Загрузка другого скина уже выполняется")
		return
	_download(url, normalized, key, cache_path)


func _download(original_url: String, normalized_url: String, key: String, cache_path: String) -> void:
	_active_url = original_url
	_active_key = key
	_active_cache_path = cache_path
	var err := _http.request(normalized_url)
	if err != OK:
		var failed_url := _active_url
		_clear_active_request()
		_fail(failed_url, "Ошибка запуска HTTP-запроса: " + str(err))


func _on_request_completed(result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	var original_url := _active_url
	var cache_path := _active_cache_path
	_clear_active_request()
	if original_url.is_empty():
		return
	if result != HTTPRequest.RESULT_SUCCESS:
		_fail(original_url, "Сетевая ошибка загрузки (код: " + str(result) + ")")
		return
	if response_code < 200 or response_code >= 300:
		_fail(original_url, "Сервер вернул статус HTTP " + str(response_code))
		return
	if body.is_empty() or body.size() < 4:
		_fail(original_url, "Получен пустой или слишком короткий файл")
		return
	if body.size() > MAX_SIZE_BYTES:
		_fail(original_url, "Файл превышает лимит 60 МБ")
		return
	var is_gltf_binary := body[0] == 0x67 and body[1] == 0x6C and body[2] == 0x54 and body[3] == 0x46
	var is_json_start := body[0] == 0x7B
	if not (is_gltf_binary or is_json_start):
		_fail(original_url, "Файл не является glTF/VRM (вероятно, Google Drive вернул HTML-страницу)")
		return
	var file := FileAccess.open(cache_path, FileAccess.WRITE)
	if file == null:
		_fail(original_url, "Не удалось сохранить файл в кэш")
		return
	file.store_buffer(body)
	file.close()
	if not _verify(cache_path):
		if FileAccess.file_exists(cache_path):
			DirAccess.remove_absolute(cache_path)
		_fail(original_url, "Файл не прошёл проверку перед загрузкой")
		return
	_last_url = original_url
	_save_last_skin_meta(original_url)
	_load_vrm(original_url, cache_path)


func _verify(cache_path: String) -> bool:
	if not FileAccess.file_exists(cache_path):
		return false
	var file := FileAccess.open(cache_path, FileAccess.READ)
	if file == null:
		return false
	var size := file.get_length()
	file.close()
	if size < 4 or size > MAX_SIZE_BYTES:
		return false
	return _has_valid_model_header(cache_path)


func _load_vrm(original_url: String, cache_path: String) -> void:
	var gltf := GLTFDocument.new()
	var vrm_extension: GLTFDocumentExtension = null
	if ResourceLoader.exists("res://addons/vrm/vrm_extension.gd"):
		var ext_script = preload("res://addons/vrm/vrm_extension.gd")
		vrm_extension = ext_script.new() as GLTFDocumentExtension
		if vrm_extension:
			GLTFDocument.register_gltf_document_extension(vrm_extension, true)
	else:
		push_warning("SkinManager: плагин vrm не найден — VRM-специфика не применится")

	var state := GLTFState.new()
	state.set_additional_data(&"vrm/head_hiding_method", 0)
	state.set_additional_data(&"vrm/first_person_layers", 2)
	state.set_additional_data(&"vrm/third_person_layers", 4)
	state.handle_binary_image = GLTFState.HANDLE_BINARY_EMBED_AS_UNCOMPRESSED

	var err := gltf.append_from_file(cache_path, state, 0)

	if vrm_extension:
		GLTFDocument.unregister_gltf_document_extension(vrm_extension)

	if err != OK:
		if FileAccess.file_exists(cache_path):
			DirAccess.remove_absolute(cache_path)
		_fail(original_url, "Ошибка парсинга VRM (код: " + str(err) + ")")
		return

	var root_node := gltf.generate_scene(state)
	if root_node == null or not (root_node is Node3D):
		_fail(original_url, "Не удалось создать 3D-сцену из VRM")
		return

	var scene_3d := root_node as Node3D
	var packed := PackedScene.new()
	if packed.pack(scene_3d) == OK:
		_last_scene = packed

	skin_ready.emit(original_url, scene_3d)

func apply_last_skin_to(target: Node) -> void:
	if target == null:
		return
	if _last_scene != null and _last_scene.can_instantiate():
		var inst := _last_scene.instantiate()
		if inst is Node3D:
			if target.has_method("_on_skin_ready"):
				target._on_skin_ready(_last_url, inst as Node3D)
			elif "_body" in target and target._body != null and target._body.has_method("set_skin_model"):
				target._body.set_skin_model(inst as Node3D)
			return
	if not _last_url.is_empty():
		get_skin(_last_url)


func _save_last_skin_meta(url: String) -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("skin", "last_url", url)
	cfg.save(LAST_SKIN_META_PATH)


func _load_last_skin_meta() -> void:
	if not FileAccess.file_exists(LAST_SKIN_META_PATH):
		return
	var cfg := ConfigFile.new()
	if cfg.load(LAST_SKIN_META_PATH) == OK:
		_last_url = str(cfg.get_value("skin", "last_url", ""))


func _clear_active_request() -> void:
	_active_url = ""
	_active_key = ""
	_active_cache_path = ""


func _fail(url: String, reason: String) -> void:
	push_warning("SkinManager: " + reason + " (" + url + ")")
	skin_failed.emit(url, reason)
