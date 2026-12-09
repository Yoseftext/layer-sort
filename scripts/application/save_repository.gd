class_name SaveRepository
extends RefCounted

const SCHEMA_V1: int = 1
const SCHEMA: int = 2
const LIMIT: int = 32768
const MAX_SEQUENCE: int = 1000000000
const SLOTS: Array[String] = ["a", "b", "c"]
var directory: String = "user://"
var _future_blocked: bool = false


func load_latest(catalog: LevelCatalog) -> Dictionary:
	var best: Dictionary = {"ok": false, "sequence": -1}
	var found: bool = false
	var invalid: bool = false
	var future: bool = false
	var best_slot: String = ""
	for slot: String in SLOTS:
		var path: String = _slot_path(slot)
		if not FileAccess.file_exists(path):
			continue
		found = true
		var candidate: Dictionary = _read(path, catalog)
		if candidate.get("status") == "UNSUPPORTED_VERSION":
			future = true
		elif candidate.ok and candidate.sequence > best.sequence:
			best = candidate
			best_slot = slot
		elif not candidate.ok:
			invalid = true
	_future_blocked = future
	if future:
		return {"ok": false, "status": "UNSUPPORTED_VERSION", "write_blocked": true}
	if best.ok:
		var base_status: String = "RECOVERED" if invalid else "OK"
		best["status"] = base_status
		best["write_blocked"] = false
		best["migrated"] = false
		best["migration_failed"] = false
		best["migration_status"] = ""
		if int(best.get("schema_version", 0)) == SCHEMA_V1:
			var upgrade: Dictionary = _upgrade_schema1(best, catalog)
			if upgrade.ok:
				var verified: Dictionary = upgrade.verified
				verified["status"] = base_status
				verified["write_blocked"] = false
				verified["migrated"] = true
				verified["migration_failed"] = false
				verified["migration_status"] = "OK"
				verified["source_slot"] = best_slot
				verified["target_slot"] = upgrade.slot
				return verified
			best["migration_failed"] = true
			best["migration_status"] = String(upgrade.get("status", "WRITE_FAILED"))
		return best
	return {"ok": false, "status": "CORRUPT" if found else "NO_SAVE", "write_blocked": false}


func write_result(sequence: int, completed: Dictionary, active: Dictionary, catalog: LevelCatalog = null) -> Dictionary:
	if _future_blocked:
		return {"ok": false, "status": "UNSUPPORTED_VERSION"}
	var resolved_catalog: Dictionary = _resolve_catalog(catalog)
	if not resolved_catalog.ok:
		return {"ok": false, "status": str(resolved_catalog.get("error", "INVALID_CATALOG"))}
	var active_catalog: LevelCatalog = resolved_catalog.catalog
	var scan: Dictionary = _scan_slots_for_write(active_catalog)
	if scan.future:
		_future_blocked = true
		return {"ok": false, "status": "UNSUPPORTED_VERSION"}
	if sequence < 1 or sequence > MAX_SEQUENCE:
		return {"ok": false, "status": "INVALID_SEQUENCE"}
	if scan.corrupt:
		return {"ok": false, "status": "CORRUPT"}
	if sequence <= int(scan.max_sequence):
		return {"ok": false, "status": "STALE_SEQUENCE"}
	var progress: Progression = Progression.new(active_catalog)
	if not progress.load_records(completed):
		return {"ok": false, "status": "INVALID_PAYLOAD"}
	var intended_check: Dictionary = _extract_intended_level_for_write(active, progress, active_catalog)
	if not intended_check.ok:
		return {"ok": false, "status": "INVALID_PAYLOAD"}
	var intended_level_id: String = String(intended_check.level_id)
	var unlocked_ids: Array[String] = _unlocked_ids_for(progress, active_catalog)
	var payload: Dictionary = {
		"save_schema_version": SCHEMA,
		"sequence": sequence,
		"completed": progress.completed,
		"prior_unlocked_ids": unlocked_ids,
		"intended_level_id": intended_level_id,
	}
	var body: String = JSON.stringify(payload, "", true)
	var parsed: Variant = JSON.parse_string(body)
	if not parsed is Dictionary:
		return {"ok": false, "status": "INVALID_PAYLOAD"}
	var envelope: Dictionary = {"payload": payload, "checksum": JSON.stringify(parsed, "", true).sha256_text()}
	var serialized: String = JSON.stringify(envelope)
	if serialized.to_utf8_buffer().size() > LIMIT:
		return {"ok": false, "status": "PAYLOAD_TOO_LARGE"}
	var slot: String = str(scan.target_slot)
	var target: String = _slot_path(slot)
	var temporary: String = target + ".tmp"
	if not _write_temp(temporary, serialized):
		_discard_temp(temporary)
		return {"ok": false, "status": "WRITE_FAILED"}
	var temp_check: Dictionary = _read(temporary, active_catalog)
	if not _matches_written(temp_check, sequence, progress.completed, unlocked_ids, intended_level_id):
		_discard_temp(temporary)
		return {"ok": false, "status": "VERIFY_FAILED"}
	if not _replace_temp(temporary, target):
		_discard_temp(temporary)
		return {"ok": false, "status": "REPLACE_FAILED"}
	var verified: Dictionary = _read(target, active_catalog)
	if not _matches_written(verified, sequence, progress.completed, unlocked_ids, intended_level_id):
		return {"ok": false, "status": "VERIFY_FAILED"}
	return {"ok": true, "status": "OK", "slot": slot, "sequence": sequence, "verified": verified}


func write(sequence: int, completed: Dictionary, active: Dictionary, catalog: LevelCatalog = null) -> bool:
	return write_result(sequence, completed, active, catalog).ok


func _upgrade_schema1(best: Dictionary, catalog: LevelCatalog) -> Dictionary:
	var next_sequence: int = int(best.sequence) + 1
	var intended: String = String(best.get("intended_level_id", ""))
	var active_arg: Dictionary = {} if intended.is_empty() else {"intended_level_id": intended}
	return write_result(next_sequence, best.completed, active_arg, catalog)


func _resolve_catalog(catalog: LevelCatalog) -> Dictionary:
	if catalog != null:
		return {"ok": true, "catalog": catalog}
	return LevelCatalog.load_catalog()


func _slot_path(slot: String) -> String:
	return directory.path_join("save_" + slot + ".json")


func _scan_slots_for_write(catalog: LevelCatalog) -> Dictionary:
	var free_slot: String = ""
	var invalid_slot: String = ""
	var valid_slots: Array[Dictionary] = []
	var max_sequence: int = 0
	var newest_slot: String = ""
	var future: bool = false
	var found: bool = false
	for slot: String in SLOTS:
		var path: String = _slot_path(slot)
		if not FileAccess.file_exists(path):
			if free_slot.is_empty():
				free_slot = slot
			continue
		found = true
		var durable: Dictionary = _read_durable(path, catalog)
		if durable.get("status") == "UNSUPPORTED_VERSION":
			future = true
			continue
		if not durable.ok:
			if invalid_slot.is_empty():
				invalid_slot = slot
			continue
		var seq: int = int(durable.sequence)
		valid_slots.append({"slot": slot, "sequence": seq})
		if seq > max_sequence:
			max_sequence = seq
			newest_slot = slot
	var corrupt: bool = found and not future and valid_slots.is_empty()
	var target_slot: String = ""
	if not corrupt:
		if not free_slot.is_empty():
			target_slot = free_slot
		elif not invalid_slot.is_empty():
			target_slot = invalid_slot
		else:
			var oldest_seq: int = MAX_SEQUENCE + 1
			for entry: Dictionary in valid_slots:
				if entry.slot == newest_slot:
					continue
				if int(entry.sequence) < oldest_seq:
					oldest_seq = int(entry.sequence)
					target_slot = str(entry.slot)
	return {
		"future": future,
		"corrupt": corrupt,
		"max_sequence": max_sequence,
		"newest_slot": newest_slot,
		"target_slot": target_slot,
	}


func _write_temp(path: String, contents: String) -> bool:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(contents)
	file.flush()
	var written: bool = file.get_error() == OK
	file.close()
	return written


func _discard_temp(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _replace_temp(temporary: String, target: String) -> bool:
	return DirAccess.rename_absolute(ProjectSettings.globalize_path(temporary), ProjectSettings.globalize_path(target)) == OK


func _read_envelope(path: String) -> Dictionary:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null or file.get_length() > LIMIT:
		return {"ok": false}
	var parser: JSON = JSON.new()
	if parser.parse(file.get_as_text()) != OK or not parser.data is Dictionary:
		return {"ok": false}
	var envelope: Dictionary = parser.data
	if not envelope.has("payload") or not envelope.payload is Dictionary:
		return {"ok": false}
	var payload: Dictionary = envelope.payload
	if _nonnegative_integer(payload.get("save_schema_version")) and int(payload.save_schema_version) > SCHEMA:
		return {"ok": false, "status": "UNSUPPORTED_VERSION"}
	if not envelope.has("checksum") or not envelope.checksum is String:
		return {"ok": false}
	if JSON.stringify(payload, "", true).sha256_text() != envelope.checksum:
		return {"ok": false}
	if not _nonnegative_integer(payload.get("save_schema_version")):
		return {"ok": false}
	var schema_version: int = int(payload.save_schema_version)
	if schema_version != SCHEMA_V1 and schema_version != SCHEMA:
		return {"ok": false}
	if not Progression._positive_integer(payload.get("sequence")) or int(payload.sequence) > MAX_SEQUENCE:
		return {"ok": false}
	return {"ok": true, "payload": payload, "sequence": int(payload.sequence), "schema_version": schema_version}


func _read_durable(path: String, catalog: LevelCatalog) -> Dictionary:
	var env: Dictionary = _read_envelope(path)
	if not env.ok:
		return env
	var payload: Dictionary = env.payload
	var schema_version: int = int(env.schema_version)
	var progress: Progression = Progression.new(catalog)
	if not progress.load_records(payload.get("completed")):
		return {"ok": false}
	var prior_unlocked_ids: Array[String] = _unlocked_ids_for(progress, catalog)
	var intended_level_id: String = ""
	var active_discarded: bool = false
	if schema_version == SCHEMA_V1:
		var raw_active: Variant = payload.get("active")
		if raw_active is Dictionary:
			var raw_dict: Dictionary = raw_active
			if not raw_dict.is_empty():
				active_discarded = true
				var raw_id: Variant = raw_dict.get("level_id")
				if raw_id is String:
					intended_level_id = _resolve_intended_level(raw_id, progress, catalog)
		elif raw_active != null:
			active_discarded = true
	else:
		if payload.size() != 5:
			return {"ok": false}
		for key: String in ["save_schema_version", "sequence", "completed", "prior_unlocked_ids", "intended_level_id"]:
			if not payload.has(key):
				return {"ok": false}
		var unlocked_check: Dictionary = _validate_prior_unlocked_ids(payload.get("prior_unlocked_ids"), progress, catalog)
		if not unlocked_check.ok:
			return {"ok": false}
		prior_unlocked_ids = unlocked_check.ids
		var raw_intended: Variant = payload.get("intended_level_id")
		if not raw_intended is String:
			return {"ok": false}
		var intended_str: String = raw_intended
		if not intended_str.is_empty():
			if not LevelCatalog._valid_id(intended_str):
				return {"ok": false}
			intended_level_id = _resolve_intended_level(intended_str, progress, catalog)
	return {
		"ok": true,
		"sequence": int(env.sequence),
		"schema_version": schema_version,
		"payload": payload,
		"progress": progress,
		"prior_unlocked_ids": prior_unlocked_ids,
		"intended_level_id": intended_level_id,
		"active_discarded": active_discarded,
	}


func _read(path: String, catalog: LevelCatalog) -> Dictionary:
	var durable: Dictionary = _read_durable(path, catalog)
	if not durable.ok:
		return durable
	var progress: Progression = durable.progress
	return {
		"ok": true,
		"sequence": int(durable.sequence),
		"schema_version": int(durable.schema_version),
		"completed": progress.completed,
		"prior_unlocked_ids": durable.prior_unlocked_ids,
		"intended_level_id": durable.intended_level_id,
		"active": {},
		"active_discarded": durable.active_discarded,
	}


func _unlocked_ids_for(progress: Progression, catalog: LevelCatalog) -> Array[String]:
	var unlocked: Array[String] = []
	if catalog == null:
		return unlocked
	for id: String in catalog.available_level_ids:
		if progress.is_unlocked(id):
			unlocked.append(id)
	return unlocked


func _validate_prior_unlocked_ids(raw_value: Variant, progress: Progression, catalog: LevelCatalog) -> Dictionary:
	if not raw_value is Array:
		return {"ok": false}
	var seen: Dictionary = {}
	var raw_list: Array = raw_value
	for item: Variant in raw_list:
		if not item is String:
			return {"ok": false}
		var id: String = item
		if not LevelCatalog._valid_id(id) or seen.has(id):
			return {"ok": false}
		seen[id] = true
		var replacement: String = progress.replacement_for(id)
		if replacement.is_empty() and progress.is_retired(id):
			continue
		var target_id: String = id if replacement.is_empty() else replacement
		if catalog.path_for(target_id).is_empty() or not progress.is_unlocked(target_id):
			return {"ok": false}
	return {"ok": true, "ids": _unlocked_ids_for(progress, catalog)}


func _resolve_intended_level(raw_id: String, progress: Progression, catalog: LevelCatalog) -> String:
	if raw_id.is_empty() or not LevelCatalog._valid_id(raw_id) or catalog == null:
		return ""
	var replacement: String = progress.replacement_for(raw_id)
	var target_id: String = raw_id if replacement.is_empty() else replacement
	if catalog.path_for(target_id).is_empty() or not progress.is_unlocked(target_id):
		return ""
	return target_id


func _extract_intended_level_for_write(active: Dictionary, progress: Progression, catalog: LevelCatalog) -> Dictionary:
	if active.is_empty():
		return {"ok": true, "level_id": ""}
	var raw_id: Variant = active.get("intended_level_id") if active.has("intended_level_id") else active.get("level_id")
	if not raw_id is String:
		return {"ok": false}
	var level_id: String = raw_id
	if level_id.is_empty():
		return {"ok": true, "level_id": ""}
	if not LevelCatalog._valid_id(level_id) or catalog.path_for(level_id).is_empty() or not progress.is_unlocked(level_id):
		return {"ok": false}
	return {"ok": true, "level_id": level_id}


func _matches_written(
	read_back: Dictionary,
	sequence: int,
	completed: Dictionary,
	prior_unlocked_ids: Array[String],
	intended_level_id: String
) -> bool:
	if not read_back.get("ok", false):
		return false
	if int(read_back.get("schema_version", 0)) != SCHEMA:
		return false
	if int(read_back.get("sequence", -1)) != sequence:
		return false
	if read_back.get("completed") != completed:
		return false
	if read_back.get("prior_unlocked_ids") != prior_unlocked_ids:
		return false
	if String(read_back.get("intended_level_id", "")) != intended_level_id:
		return false
	var loaded_active: Variant = read_back.get("active")
	return loaded_active is Dictionary and (loaded_active as Dictionary).is_empty()


func _valid_active(value: Variant, catalog: LevelCatalog) -> bool:
	if not value is Dictionary:
		return false
	var active: Dictionary = value
	if active.is_empty():
		return true
	if not active.has("level_id") or not active.level_id is String or catalog.path_for(active.level_id).is_empty():
		return false
	if not Progression._positive_integer(active.get("content_version")) or not _nonnegative_integer(active.get("move_count")) or active.move_count > 1000000:
		return false
	var level: Dictionary = LevelLoader.read_file(catalog.path_for(active.level_id))
	if not level.ok or level.state.content_version != active.content_version:
		return false
	if not active.has("tubes") or not active.tubes is Array or active.tubes.size() != level.state.tubes.size():
		return false
	var counts: Dictionary = {}
	for tube: Variant in active.tubes:
		if not tube is Array or tube.size() > level.state.capacity:
			return false
		for colour: Variant in tube:
			if not _nonnegative_integer(colour) or colour >= level.palette.size():
				return false
			counts[int(colour)] = int(counts.get(int(colour), 0)) + 1
	for index: int in range(level.palette.size()):
		if counts.get(index, 0) != level.state.capacity:
			return false
	return CircuitRules.valid_saved(level.state, active)


static func _nonnegative_integer(value: Variant) -> bool:
	return (typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT) and is_finite(float(value)) and value >= 0 and float(value) == float(int(value))
