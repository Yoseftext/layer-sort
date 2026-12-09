class_name LevelCatalog
extends RefCounted

const CATALOG_PATH: String = "res://content/levels/catalog.json"
const LEVEL_DIR: String = "res://content/levels/"
const MAX_CATALOG_BYTES: int = 16384
const MAX_AVAILABLE_LEVELS: int = 100
const MAX_METADATA_ENTRIES: int = 256
const MAX_PREREQS_PER_TARGET: int = 64
const REQUIRED_KEYS: Array[String] = ["schema_version", "entry_level_id", "available_level_ids"]
const OPTIONAL_KEYS: Array[String] = ["retired_level_ids", "level_replacements", "prior_unlocks"]

var entry_level_id: String = ""
var available_level_ids: Array[String] = []
var retired_level_ids: Array[String] = []
var level_replacements: Dictionary = {}
var prior_unlocks: Dictionary = {}


static func load_catalog() -> Dictionary:
	var file: FileAccess = FileAccess.open(CATALOG_PATH, FileAccess.READ)
	if file == null:
		return {"ok": false, "error": "CATALOG_NOT_FOUND"}
	if file.get_length() > MAX_CATALOG_BYTES:
		return {"ok": false, "error": "CATALOG_TOO_LARGE"}
	var parser: JSON = JSON.new()
	if parser.parse(file.get_as_text()) != OK:
		return {"ok": false, "error": "INVALID_CATALOG_JSON"}
	return from_data(parser.data)


static func from_data(value: Variant) -> Dictionary:
	if not value is Dictionary:
		return {"ok": false, "error": "INVALID_CATALOG"}
	var data: Dictionary = value
	if not data.has("schema_version") or not _is_exact_int(data.schema_version, 1, 1):
		return {"ok": false, "error": "INVALID_CATALOG_SCHEMA"}
	for required_key: String in REQUIRED_KEYS:
		if not data.has(required_key):
			return {"ok": false, "error": "INVALID_CATALOG_FIELDS"}
	for raw_key: Variant in data:
		if not raw_key is String:
			return {"ok": false, "error": "INVALID_CATALOG_FIELDS"}
		var key: String = raw_key
		if not REQUIRED_KEYS.has(key) and not OPTIONAL_KEYS.has(key):
			return {"ok": false, "error": "INVALID_CATALOG_FIELDS"}
	if not data.entry_level_id is String or not data.available_level_ids is Array:
		return {"ok": false, "error": "INVALID_CATALOG_FIELDS"}
	if data.available_level_ids.is_empty() or data.available_level_ids.size() > MAX_AVAILABLE_LEVELS:
		return {"ok": false, "error": "INVALID_CATALOG_SIZE"}

	var catalog: LevelCatalog = LevelCatalog.new()
	var available_set: Dictionary = {}
	for raw_id: Variant in data.available_level_ids:
		if not raw_id is String or not _valid_id(raw_id) or available_set.has(raw_id):
			return {"ok": false, "error": "INVALID_LEVEL_ID"}
		var level_id: String = raw_id
		available_set[level_id] = true
		catalog.available_level_ids.append(level_id)
	var entry_id: String = data.entry_level_id
	if not _valid_id(entry_id) or not available_set.has(entry_id):
		return {"ok": false, "error": "ENTRY_NOT_AVAILABLE"}
	catalog.entry_level_id = entry_id

	var retired_set: Dictionary = {}
	if data.has("retired_level_ids"):
		var retired_check: Dictionary = _parse_retired_ids(data.get("retired_level_ids"), available_set)
		if not retired_check.ok:
			return retired_check
		catalog.retired_level_ids = retired_check.ids
		retired_set = retired_check.set

	var replacement_set: Dictionary = {}
	if data.has("level_replacements"):
		var rep_check: Dictionary = _parse_replacements(data.get("level_replacements"), available_set, retired_set)
		if not rep_check.ok:
			return rep_check
		catalog.level_replacements = rep_check.replacements
		replacement_set = rep_check.set

	if data.has("prior_unlocks"):
		var prior_check: Dictionary = _parse_prior_unlocks(data.get("prior_unlocks"), available_set, retired_set, replacement_set)
		if not prior_check.ok:
			return prior_check
		catalog.prior_unlocks = prior_check.priors

	return {"ok": true, "catalog": catalog}


func path_for(level_id: String) -> String:
	if not _valid_id(level_id) or not available_level_ids.has(level_id):
		return ""
	return LEVEL_DIR + level_id + ".json"


static func _valid_id(level_id: String) -> bool:
	return not level_id.is_empty() and level_id.length() <= 64 and level_id.begins_with("level_") and level_id.is_valid_identifier()


static func _is_exact_int(value: Variant, min_val: int, max_val: int) -> bool:
	if typeof(value) == TYPE_INT:
		var integer: int = value
		return integer >= min_val and integer <= max_val
	if typeof(value) == TYPE_FLOAT:
		var number: float = value
		return is_finite(number) and number >= float(min_val) and number <= float(max_val) and number == float(int(number))
	return false


static func _parse_retired_ids(raw_value: Variant, available_set: Dictionary) -> Dictionary:
	if not raw_value is Array:
		return {"ok": false, "error": "INVALID_RETIRED_IDS"}
	var raw_array: Array = raw_value
	if raw_array.size() > MAX_METADATA_ENTRIES:
		return {"ok": false, "error": "INVALID_RETIRED_IDS"}
	var ids: Array[String] = []
	var retired_set: Dictionary = {}
	for item: Variant in raw_array:
		if not item is String or not _valid_id(item):
			return {"ok": false, "error": "INVALID_RETIRED_IDS"}
		var retired_id: String = item
		if available_set.has(retired_id) or retired_set.has(retired_id):
			return {"ok": false, "error": "INVALID_RETIRED_IDS"}
		retired_set[retired_id] = true
		ids.append(retired_id)
	return {"ok": true, "ids": ids, "set": retired_set}


static func _parse_replacements(raw_value: Variant, available_set: Dictionary, retired_set: Dictionary) -> Dictionary:
	if not raw_value is Dictionary:
		return {"ok": false, "error": "INVALID_LEVEL_REPLACEMENTS"}
	var raw_dict: Dictionary = raw_value
	if raw_dict.size() > MAX_METADATA_ENTRIES:
		return {"ok": false, "error": "INVALID_LEVEL_REPLACEMENTS"}
	var replacements: Dictionary = {}
	var replacement_set: Dictionary = {}
	for raw_old: Variant in raw_dict:
		var raw_new: Variant = raw_dict[raw_old]
		if not raw_old is String or not raw_new is String:
			return {"ok": false, "error": "INVALID_LEVEL_REPLACEMENTS"}
		var old_id: String = raw_old
		var new_id: String = raw_new
		if not _valid_id(old_id) or not _valid_id(new_id) or old_id == new_id:
			return {"ok": false, "error": "INVALID_LEVEL_REPLACEMENTS"}
		if available_set.has(old_id) or retired_set.has(old_id) or not available_set.has(new_id):
			return {"ok": false, "error": "INVALID_LEVEL_REPLACEMENTS"}
		replacement_set[old_id] = true
		replacements[old_id] = new_id
	return {"ok": true, "replacements": replacements, "set": replacement_set}


static func _parse_prior_unlocks(
	raw_value: Variant,
	available_set: Dictionary,
	retired_set: Dictionary,
	replacement_set: Dictionary
) -> Dictionary:
	if not raw_value is Dictionary:
		return {"ok": false, "error": "INVALID_PRIOR_UNLOCKS"}
	var raw_dict: Dictionary = raw_value
	if raw_dict.size() > MAX_METADATA_ENTRIES:
		return {"ok": false, "error": "INVALID_PRIOR_UNLOCKS"}
	var priors: Dictionary = {}
	for raw_target: Variant in raw_dict:
		if not raw_target is String or not _valid_id(raw_target):
			return {"ok": false, "error": "INVALID_PRIOR_UNLOCKS"}
		var target_id: String = raw_target
		if not available_set.has(target_id):
			return {"ok": false, "error": "INVALID_PRIOR_UNLOCKS"}
		var raw_prereqs: Variant = raw_dict[raw_target]
		var normalized: Array[String] = []
		if raw_prereqs is String:
			var prereq: String = raw_prereqs
			if not _valid_prior_prereq(prereq, target_id, available_set, retired_set, replacement_set):
				return {"ok": false, "error": "INVALID_PRIOR_UNLOCKS"}
			normalized.append(prereq)
		elif raw_prereqs is Array:
			var prereq_array: Array = raw_prereqs
			if prereq_array.is_empty() or prereq_array.size() > MAX_PREREQS_PER_TARGET:
				return {"ok": false, "error": "INVALID_PRIOR_UNLOCKS"}
			for raw_prereq: Variant in prereq_array:
				if not raw_prereq is String:
					return {"ok": false, "error": "INVALID_PRIOR_UNLOCKS"}
				var prereq: String = raw_prereq
				if not _valid_prior_prereq(prereq, target_id, available_set, retired_set, replacement_set) or normalized.has(prereq):
					return {"ok": false, "error": "INVALID_PRIOR_UNLOCKS"}
				normalized.append(prereq)
		else:
			return {"ok": false, "error": "INVALID_PRIOR_UNLOCKS"}
		priors[target_id] = normalized
	return {"ok": true, "priors": priors}


static func _valid_prior_prereq(
	prereq: String,
	target_id: String,
	available_set: Dictionary,
	retired_set: Dictionary,
	replacement_set: Dictionary
) -> bool:
	if prereq == target_id or not _valid_id(prereq):
		return false
	return available_set.has(prereq) or retired_set.has(prereq) or replacement_set.has(prereq)
