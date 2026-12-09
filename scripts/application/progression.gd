class_name Progression
extends RefCounted

var catalog: LevelCatalog
var completed: Dictionary = {}

var _active_set: Dictionary = {}
var _retired_set: Dictionary = {}
var _replacements: Dictionary = {}
var _prior_unlocks: Dictionary = {}


func _init(
	level_catalog: LevelCatalog,
	trusted_retired_ids: Array = [],
	trusted_replacements: Dictionary = {},
	trusted_prior_unlocks: Dictionary = {}
) -> void:
	catalog = level_catalog
	_configure_metadata(trusted_retired_ids, trusted_replacements, trusted_prior_unlocks)


func is_unlocked(id: String) -> bool:
	if catalog == null or not _active_set.has(id):
		return false
	var index: int = catalog.available_level_ids.find(id)
	if index < 0:
		return false
	if index == 0 or id == catalog.entry_level_id:
		return true
	if completed.has(id):
		return true
	if completed.has(catalog.available_level_ids[index - 1]):
		return true
	return _has_prior_unlock(id)


func record_win(id: String, moves: int) -> bool:
	if not is_unlocked(id) or moves < 1:
		return false
	if completed.has(id):
		return false
	completed[id] = {"stars": 1, "best_moves": moves}
	return true


func load_records(value: Variant) -> bool:
	if catalog == null or not value is Dictionary:
		return false
	var records: Dictionary = value
	var validated: Dictionary = {}
	for raw_id: Variant in records:
		if not raw_id is String or not LevelCatalog._valid_id(raw_id):
			return false
		var id: String = raw_id
		var raw_record: Variant = records[raw_id]
		if not raw_record is Dictionary:
			return false
		var record: Dictionary = raw_record
		if record.size() != 2 or not record.has("stars") or not record.has("best_moves"):
			return false
		if not _positive_integer(record.stars) or int(record.stars) != 1 or not _positive_integer(record.best_moves):
			return false
		var target_id: String = _resolve_target_id(id)
		if target_id.is_empty():
			return false
		var normalized: Dictionary = {"stars": int(record.stars), "best_moves": int(record.best_moves)}
		if target_id != id:
			_store_validated_record(validated, id, normalized.duplicate())
		_store_validated_record(validated, target_id, normalized)
	completed = validated
	return true


func is_completed(id: String) -> bool:
	return completed.has(id)


func is_retired(id: String) -> bool:
	return _retired_set.has(id)


func replacement_for(id: String) -> String:
	return String(_replacements.get(id, ""))


func best_moves_for(id: String) -> int:
	if not completed.has(id):
		return 0
	return int(completed[id]["best_moves"])


func active_completed_ids() -> Array[String]:
	var result: Array[String] = []
	if catalog == null:
		return result
	for id: String in catalog.available_level_ids:
		if completed.has(id) and not result.has(id):
			result.append(id)
	return result


func completed_count() -> int:
	return active_completed_ids().size()


func total_count() -> int:
	return 0 if catalog == null else catalog.available_level_ids.size()


func is_campaign_complete() -> bool:
	return catalog != null and not catalog.available_level_ids.is_empty() and completed_count() == catalog.available_level_ids.size()


func retired_wins() -> Dictionary:
	var result: Dictionary = {}
	for raw_id: Variant in completed:
		if raw_id is String and _retired_set.has(raw_id):
			result[raw_id] = completed[raw_id].duplicate()
	return result


func _configure_metadata(
	trusted_retired_ids: Array,
	trusted_replacements: Dictionary,
	trusted_prior_unlocks: Dictionary
) -> void:
	_active_set.clear()
	_retired_set.clear()
	_replacements.clear()
	_prior_unlocks.clear()
	if catalog == null:
		return
	for id: String in catalog.available_level_ids:
		if LevelCatalog._valid_id(id):
			_active_set[id] = true
	_load_retired_ids(trusted_retired_ids)
	_load_replacements(trusted_replacements)
	_load_prior_unlocks(trusted_prior_unlocks)


func _load_retired_ids(trusted_retired_ids: Array) -> void:
	var raw_retired: Array = []
	var catalog_retired: Variant = catalog.get("retired_level_ids")
	if catalog_retired == null:
		catalog_retired = catalog.get("retired_ids")
	if catalog_retired is Array:
		raw_retired.append_array(catalog_retired)
	raw_retired.append_array(trusted_retired_ids)
	for item: Variant in raw_retired:
		if item is String and LevelCatalog._valid_id(item) and not _active_set.has(item):
			_retired_set[item] = true


func _load_replacements(trusted_replacements: Dictionary) -> void:
	var raw_replacements: Dictionary = {}
	var catalog_replacements: Variant = catalog.get("level_replacements")
	if catalog_replacements == null:
		catalog_replacements = catalog.get("replacements")
	if catalog_replacements is Dictionary:
		raw_replacements.merge(catalog_replacements, true)
	raw_replacements.merge(trusted_replacements, true)
	for old_key: Variant in raw_replacements:
		var new_val: Variant = raw_replacements[old_key]
		if not old_key is String or not new_val is String:
			continue
		var old_id: String = old_key
		var new_id: String = new_val
		if old_id != new_id and LevelCatalog._valid_id(old_id) and not _active_set.has(old_id) and _active_set.has(new_id):
			_replacements[old_id] = new_id
			_retired_set[old_id] = true


func _load_prior_unlocks(trusted_prior_unlocks: Dictionary) -> void:
	var raw_priors: Dictionary = {}
	var catalog_priors: Variant = catalog.get("prior_unlocks")
	if catalog_priors == null:
		catalog_priors = catalog.get("prior_unlock_ids")
	if catalog_priors is Dictionary:
		raw_priors.merge(catalog_priors, true)
	raw_priors.merge(trusted_prior_unlocks, true)
	for target_key: Variant in raw_priors:
		if not target_key is String or not _active_set.has(target_key):
			continue
		var target_id: String = target_key
		var prereq_list: Array[String] = _validated_prereqs(raw_priors[target_key], target_id)
		if not prereq_list.is_empty():
			_prior_unlocks[target_id] = prereq_list


func _validated_prereqs(raw_prereqs: Variant, target_id: String) -> Array[String]:
	var prereq_list: Array[String] = []
	if raw_prereqs is String:
		if _is_known_prereq(raw_prereqs, target_id):
			prereq_list.append(raw_prereqs)
	elif raw_prereqs is Array:
		for prereq: Variant in raw_prereqs:
			if prereq is String and _is_known_prereq(prereq, target_id) and not prereq_list.has(prereq):
				prereq_list.append(prereq)
	return prereq_list


func _is_known_prereq(prereq: String, target_id: String) -> bool:
	if prereq == target_id or not LevelCatalog._valid_id(prereq):
		return false
	return _active_set.has(prereq) or _retired_set.has(prereq) or _replacements.has(prereq)


func _has_prior_unlock(id: String) -> bool:
	var prereqs: Variant = _prior_unlocks.get(id)
	if not prereqs is Array:
		return false
	var prereq_list: Array = prereqs
	for prereq_item: Variant in prereq_list:
		var prereq: String = str(prereq_item)
		if completed.has(prereq):
			return true
		if _replacements.has(prereq) and completed.has(_replacements[prereq]):
			return true
	return false


func _resolve_target_id(id: String) -> String:
	if _active_set.has(id):
		return id
	if _replacements.has(id):
		return String(_replacements[id])
	if _retired_set.has(id):
		return id
	return ""


static func _store_validated_record(validated: Dictionary, target_id: String, normalized: Dictionary) -> void:
	if validated.has(target_id):
		var existing: Dictionary = validated[target_id]
		existing["stars"] = maxi(int(existing["stars"]), int(normalized["stars"]))
		existing["best_moves"] = mini(int(existing["best_moves"]), int(normalized["best_moves"]))
	else:
		validated[target_id] = normalized


static func _positive_integer(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		var integer: int = value
		return integer >= 1 and integer <= 1000000000
	if typeof(value) == TYPE_FLOAT:
		var number: float = value
		return is_finite(number) and number >= 1.0 and number <= 1000000000.0 and number == float(int(number))
	return false
