class_name LevelLoader
extends RefCounted

const MAX_FILE_BYTES: int = 16384
const MAX_CONTENT_VERSION: int = 100
const LEVEL_DIR: String = "res://content/levels"
const SCHEMA_1_REQUIRED: Array[String] = [
	"schema_version",
	"level_id",
	"content_version",
	"capacity",
	"palette",
	"tubes_bottom_to_top",
	"mechanics",
]
const SCHEMA_2_REQUIRED: Array[String] = [
	"schema_version",
	"puzzle_id",
	"content_version",
	"capacity",
	"palette",
	"tubes_bottom_to_top",
	"mechanics",
]


## Strict, finite LevelLoader supporting Content Schema 1 and Content Schema 2.
static func read_file(path: String, expected_level_id: String = "") -> Dictionary:
	if (
		path.is_empty()
		or path != path.simplify_path()
		or path.get_base_dir() != LEVEL_DIR
		or not path.get_file().begins_with("level_")
		or not path.ends_with(".json")
	):
		return {"ok": false, "error": "INVALID_PATH"}
	var path_id: String = path.get_file().trim_suffix(".json")
	if not LevelCatalog._valid_id(path_id):
		return {"ok": false, "error": "INVALID_PATH"}
	if not expected_level_id.is_empty() and (not LevelCatalog._valid_id(expected_level_id) or path_id != expected_level_id):
		return {"ok": false, "error": "CATALOG_ID_MISMATCH"}
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {"ok": false, "error": "FILE_NOT_FOUND"}
	if file.get_length() > MAX_FILE_BYTES:
		return {"ok": false, "error": "LEVEL_TOO_LARGE"}
	var text: String = file.get_as_text()
	if text.length() > MAX_FILE_BYTES:
		return {"ok": false, "error": "LEVEL_TOO_LARGE"}
	var parser: JSON = JSON.new()
	if parser.parse(text) != OK:
		return {"ok": false, "error": "INVALID_JSON"}
	return from_data(parser.data, path_id if expected_level_id.is_empty() else expected_level_id)


static func load_from_catalog(catalog: LevelCatalog, level_id: String) -> Dictionary:
	if catalog == null or not LevelCatalog._valid_id(level_id):
		return {"ok": false, "error": "CATALOG_ID_MISMATCH"}
	var path: String = catalog.path_for(level_id)
	if path.is_empty():
		return {"ok": false, "error": "CATALOG_ID_MISMATCH"}
	return read_file(path, level_id)


static func from_data(value: Variant, expected_level_id: String = "") -> Dictionary:
	if not value is Dictionary:
		return {"ok": false, "error": "INVALID_ROOT"}
	var data: Dictionary = value
	if not data.has("schema_version"):
		return {"ok": false, "error": "MISSING_SCHEMA_VERSION"}
	if not _is_bounded_int(data.schema_version, 1, 2):
		return {"ok": false, "error": "UNSUPPORTED_VERSION_OR_FIELDS"}
	var schema_version: int = int(data.schema_version)
	var fields_check: Dictionary = _validate_schema_fields(data, schema_version)
	if not fields_check.ok:
		return fields_check
	var id_check: Dictionary = _validate_id(fields_check.raw_id, expected_level_id)
	if not id_check.ok:
		return id_check
	if not _is_bounded_int(data.content_version, 1, MAX_CONTENT_VERSION):
		return {"ok": false, "error": "UNSUPPORTED_VERSION_OR_FIELDS"}
	if not _is_bounded_int(data.capacity, 4, 4):
		return {"ok": false, "error": "INVALID_CAPACITY"}
	var palette_check: Dictionary = _validate_palette(data.palette)
	if not palette_check.ok:
		return palette_check
	if not data.mechanics is Array:
		return {"ok": false, "error": "UNSUPPORTED_MECHANIC"}
	var layout_check: Dictionary = _validate_layout(schema_version, data)
	if not layout_check.ok:
		return layout_check
	var state_check: Dictionary = _build_state(data, id_check.puzzle_id, palette_check.palette.size())
	if not state_check.ok:
		return state_check
	return {
		"ok": true,
		"state": state_check.state,
		"palette": palette_check.palette,
		"schema_version": schema_version,
		"puzzle_id": id_check.puzzle_id,
		"layout": layout_check.layout,
	}


static func _validate_schema_fields(data: Dictionary, schema_version: int) -> Dictionary:
	var required: Array[String] = SCHEMA_1_REQUIRED if schema_version == 1 else SCHEMA_2_REQUIRED
	for key: String in required:
		if not data.has(key):
			return {"ok": false, "error": "MISSING_" + key.to_upper()}
	var expected_size: int = required.size()
	if schema_version == 2 and data.has("layout"):
		expected_size += 1
	if data.size() != expected_size:
		return {"ok": false, "error": "UNSUPPORTED_VERSION_OR_FIELDS"}
	return {"ok": true, "raw_id": data.level_id if schema_version == 1 else data.puzzle_id}


static func _validate_id(raw_id: Variant, expected_level_id: String) -> Dictionary:
	if not raw_id is String:
		return {"ok": false, "error": "INVALID_ID"}
	var puzzle_id: String = raw_id
	if puzzle_id.is_empty() or puzzle_id.length() > 64 or not puzzle_id.is_valid_identifier():
		return {"ok": false, "error": "INVALID_ID"}
	if not expected_level_id.is_empty() and puzzle_id != expected_level_id:
		return {"ok": false, "error": "CATALOG_ID_MISMATCH"}
	return {"ok": true, "puzzle_id": puzzle_id}


static func _validate_palette(raw_palette: Variant) -> Dictionary:
	if not raw_palette is Array or raw_palette.size() < 2 or raw_palette.size() > 6:
		return {"ok": false, "error": "INVALID_PALETTE"}
	var names: Dictionary = {}
	for item: Variant in raw_palette:
		if not item is String:
			return {"ok": false, "error": "INVALID_PALETTE"}
		var colour_name: String = item
		if colour_name.is_empty() or colour_name.length() > 32 or names.has(colour_name):
			return {"ok": false, "error": "INVALID_PALETTE"}
		names[colour_name] = true
	return {"ok": true, "palette": raw_palette.duplicate()}


static func _validate_layout(schema_version: int, data: Dictionary) -> Dictionary:
	if schema_version == 1 or not data.has("layout"):
		return {"ok": true, "layout": {"mode": "auto"}}
	var raw_layout: Variant = data.get("layout")
	if not raw_layout is Dictionary:
		return {"ok": false, "error": "INVALID_LAYOUT"}
	var layout_dict: Dictionary = raw_layout
	if layout_dict.size() != 1 or not layout_dict.has("mode") or not layout_dict.mode is String or layout_dict.mode != "auto":
		return {"ok": false, "error": "INVALID_LAYOUT"}
	return {"ok": true, "layout": {"mode": "auto"}}


static func _build_state(data: Dictionary, puzzle_id: String, palette_size: int) -> Dictionary:
	if not data.tubes_bottom_to_top is Array or data.tubes_bottom_to_top.size() < 3 or data.tubes_bottom_to_top.size() > 6:
		return {"ok": false, "error": "INVALID_TUBES"}
	var state: GameState = GameState.new()
	state.level_id = puzzle_id
	state.content_version = int(data.content_version)
	state.capacity = int(data.capacity)
	var empty_count: int = 0
	var colour_counts: Array[int] = []
	colour_counts.resize(palette_size)
	colour_counts.fill(0)
	for raw_tube: Variant in data.tubes_bottom_to_top:
		if not raw_tube is Array or raw_tube.size() > state.capacity:
			return {"ok": false, "error": "INVALID_TUBE"}
		var layers: Array[int] = []
		if raw_tube.is_empty():
			empty_count += 1
		for colour: Variant in raw_tube:
			if not _is_bounded_int(colour, 0, palette_size - 1):
				return {"ok": false, "error": "INVALID_COLOUR"}
			var colour_index: int = int(colour)
			layers.append(colour_index)
			colour_counts[colour_index] += 1
		state.tubes.append(TubeModel.new(layers))
	if empty_count < 1 or empty_count > 2:
		return {"ok": false, "error": "INVALID_EMPTY_COUNT"}
	for amount: int in colour_counts:
		if amount != state.capacity:
			return {"ok": false, "error": "INVALID_COLOUR_QUANTITY"}
	var mechanic: Dictionary = CircuitRules.parse(data.mechanics, state.tubes.size(), palette_size)
	if not mechanic.ok:
		return {"ok": false, "error": "UNSUPPORTED_MECHANIC"}
	state.circuit = mechanic.definition
	if not state.circuit.is_empty() and state.tubes[int(state.circuit.sensor_tube)].top() == int(state.circuit.target_colour):
		return {"ok": false, "error": "INITIAL_SENSOR_ACTIVE"}
	if WinRules.is_won(state):
		return {"ok": false, "error": "ALREADY_SOLVED"}
	return {"ok": true, "state": state}


static func _is_bounded_int(value: Variant, min_val: int, max_val: int) -> bool:
	if typeof(value) == TYPE_INT:
		var integer: int = value
		return integer >= min_val and integer <= max_val
	if typeof(value) == TYPE_FLOAT:
		var number: float = value
		if not is_finite(number) or number < float(min_val) or number > float(max_val):
			return false
		return number == float(int(number))
	return false
