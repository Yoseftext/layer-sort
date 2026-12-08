extends SceneTree

class StorageCatalogWithHistory extends LevelCatalog:
	var retired_level_ids: Array[String] = []


class FailWriteTempRepo extends SaveRepository:
	func _write_temp(_path: String, _contents: String) -> bool:
		return false


class FailReplaceTempRepo extends SaveRepository:
	func _replace_temp(_temporary: String, _target: String) -> bool:
		return false


var _failures: Array[String] = []


func _initialize() -> void:
	var cat_res: Dictionary = LevelCatalog.load_catalog()
	if not cat_res.ok:
		_fail("catalog_load", "LevelCatalog.load_catalog() failed")
		_finish()
		return
	var catalog: LevelCatalog = cat_res.catalog
	var fixture_text: String = FileAccess.get_file_as_string("res://tests/g5/g4_schema1_save.json")
	var fixture_parsed: Variant = JSON.parse_string(fixture_text)
	if not fixture_parsed is Dictionary:
		_fail("fixture_parse", "Failed to parse res://tests/g5/g4_schema1_save.json")
		_finish()
		return
	var fixture: Dictionary = fixture_parsed
	var base_completed: Dictionary = fixture.payload.completed.duplicate(true)
	var base_active: Dictionary = fixture.payload.active.duplicate(true)

	_test_abc_rotation(catalog, base_completed, base_active)
	_test_extant_ab_migration(catalog, base_completed, base_active)
	_test_stale_sequence_rejected(catalog, base_completed)
	_test_missing_and_corrupt_slots(catalog, base_completed, base_active)
	_test_stale_unavailable_malformed_active(catalog, base_completed, base_active)
	_test_bounded_file_size(catalog, base_completed)
	_test_fault_injection(catalog, base_completed, base_active)
	_test_future_schema_blocks_and_no_fallback(catalog, base_completed, base_active)
	_test_invalid_durable_and_last_valid_preservation(catalog, base_completed)

	_finish()


func _finish() -> void:
	if _failures.is_empty():
		print("PHASE1-STORAGE PASS")
		quit(0)
		return
	for msg: String in _failures:
		printerr("FAIL: ", msg)
	print("PHASE1-STORAGE FAIL count=", _failures.size())
	quit(1)


func _check(cond: bool, label: String, detail: String = "") -> void:
	if not cond:
		_fail(label, detail)


func _fail(label: String, detail: String) -> void:
	_failures.append(label + (": " + detail if not detail.is_empty() else ""))


func _prep_dir(name: String) -> String:
	var dir_path: String = "user://phase1_storage_test/" + name
	var abs_dir: String = ProjectSettings.globalize_path(dir_path)
	if DirAccess.dir_exists_absolute(abs_dir):
		var da: DirAccess = DirAccess.open(abs_dir)
		if da != null:
			da.list_dir_begin()
			var entry: String = da.get_next()
			while not entry.is_empty():
				if not da.current_is_dir():
					DirAccess.remove_absolute(abs_dir.path_join(entry))
				entry = da.get_next()
			da.list_dir_end()
	DirAccess.make_dir_recursive_absolute(abs_dir)
	return dir_path


func _write_raw(path: String, contents: String) -> void:
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	f.store_string(contents)
	f.close()


func _make_envelope_json(payload: Dictionary) -> String:
	var body: String = JSON.stringify(payload, "", true)
	var envelope: Dictionary = {
		"payload": payload,
		"checksum": JSON.stringify(JSON.parse_string(body), "", true).sha256_text(),
	}
	return JSON.stringify(envelope)


func _slot_sequence(dir_path: String, slot: String) -> int:
	var path: String = dir_path.path_join("save_" + slot + ".json")
	if not FileAccess.file_exists(path):
		return -1
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not data is Dictionary or not data.has("payload") or not data.payload is Dictionary:
		return -1
	return int(data.payload.get("sequence", -1))


func _test_abc_rotation(catalog: LevelCatalog, completed: Dictionary, active: Dictionary) -> void:
	var dir: String = _prep_dir("abc_rotation")
	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir

	_check(repo.load_latest(catalog).status == "NO_SAVE", "abc_empty", "Expected NO_SAVE on empty dir")

	var r1: Dictionary = repo.write_result(1, completed, active)
	var r2: Dictionary = repo.write_result(2, completed, {})
	var r3: Dictionary = repo.write_result(3, completed, active)
	_check(r1.ok and r2.ok and r3.ok, "abc_initial_3", "Initial 3 writes should succeed")
	_check(_slot_sequence(dir, "a") == 1 and _slot_sequence(dir, "b") == 2 and _slot_sequence(dir, "c") == 3, "abc_slots_123", "Expected a=1 b=2 c=3")

	var r4: Dictionary = repo.write_result(4, completed, {})
	_check(r4.ok, "abc_write_4", "4th write should succeed")
	_check(_slot_sequence(dir, "a") == 4 and _slot_sequence(dir, "b") == 2 and _slot_sequence(dir, "c") == 3, "abc_overwrite_oldest_a", "Expected oldest a(1) overwritten with 4, newest c(3) preserved")

	var r5: Dictionary = repo.write_result(5, completed, active)
	_check(r5.ok, "abc_write_5", "5th write should succeed")
	_check(_slot_sequence(dir, "a") == 4 and _slot_sequence(dir, "b") == 5 and _slot_sequence(dir, "c") == 3, "abc_overwrite_oldest_b", "Expected oldest b(2) overwritten with 5, newest a(4) preserved")

	var loaded: Dictionary = repo.load_latest(catalog)
	_check(loaded.ok and loaded.status == "OK" and loaded.sequence == 5, "abc_load_latest", "Expected sequence 5 OK")
	_check(loaded.active.is_empty() and loaded.intended_level_id == active.get("level_id", ""), "abc_intended_preserved", "Keep durable intended level without the attempt")


func _test_extant_ab_migration(catalog: LevelCatalog, completed: Dictionary, active: Dictionary) -> void:
	var dir: String = _prep_dir("extant_ab")
	_write_raw(dir.path_join("save_a.json"), _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 10,
		"completed": completed,
		"active": {},
	}))
	_write_raw(dir.path_join("save_b.json"), _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 7,
		"completed": completed,
		"active": active,
	}))

	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	var r11: Dictionary = repo.write_result(11, completed, {})
	_check(r11.ok, "extant_ab_write_11", "Write 11 on extant A(10)/B(7) should succeed")
	_check(_slot_sequence(dir, "a") == 10 and _slot_sequence(dir, "b") == 7 and _slot_sequence(dir, "c") == 11, "extant_ab_uses_free_c", "Expected free slot c used, preserving a=10 and b=7")

	var r12: Dictionary = repo.write_result(12, completed, active)
	_check(r12.ok, "extant_ab_write_12", "Write 12 should succeed")
	_check(_slot_sequence(dir, "a") == 10 and _slot_sequence(dir, "b") == 12 and _slot_sequence(dir, "c") == 11, "extant_ab_overwrites_oldest_b", "Expected oldest b(7) overwritten, newest c(11) preserved")

	var loaded: Dictionary = repo.load_latest(catalog)
	_check(loaded.ok and loaded.sequence == 12 and loaded.status == "OK", "extant_ab_load_12", "Expected seq 12 loaded")


func _test_stale_sequence_rejected(catalog: LevelCatalog, completed: Dictionary) -> void:
	var dir: String = _prep_dir("stale_seq")
	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	_check(repo.write_result(5, completed, {}).ok, "stale_seq_seed", "Seed seq 5 should succeed")

	var eq: Dictionary = repo.write_result(5, completed, {})
	var lower: Dictionary = repo.write_result(4, completed, {})
	var zero: Dictionary = repo.write_result(0, completed, {})
	var neg: Dictionary = repo.write_result(-2, completed, {})
	_check(not eq.ok and not lower.ok and not zero.ok and not neg.ok, "stale_seq_reject", "Equal, lower, zero, negative sequences must fail")
	_check(_slot_sequence(dir, "a") == 5 and not FileAccess.file_exists(dir.path_join("save_b.json")), "stale_seq_no_write", "No slot should be written on rejected sequences")
	var loaded: Dictionary = repo.load_latest(catalog)
	_check(loaded.ok and loaded.sequence == 5, "stale_seq_intact", "Existing seq 5 must remain intact")


func _test_missing_and_corrupt_slots(catalog: LevelCatalog, completed: Dictionary, active: Dictionary) -> void:
	var dir: String = _prep_dir("missing_corrupt")
	_write_raw(dir.path_join("save_b.json"), _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 4,
		"completed": completed,
		"active": active,
	}))
	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	var original_b: String = FileAccess.get_file_as_string(dir.path_join("save_b.json"))

	_write_raw(dir.path_join("save_a.json"), "{not-valid-json")
	_write_raw(dir.path_join("save_c.json"), JSON.stringify({"payload": {"save_schema_version": 1, "sequence": 99, "completed": completed, "active": {}}, "checksum": "bad_checksum"}))
	var recovered: Dictionary = repo.load_latest(catalog)
	_check(recovered.ok and recovered.status == "RECOVERED" and recovered.sequence == 5 and recovered.get("migrated", false) and recovered.get("source_slot", "") == "b", "corrupt_ac_recovered", "Recover from valid legacy save_b and migrate to a corrupt slot")

	var repair_write: Dictionary = repo.write_result(6, completed, {})
	_check(repair_write.ok and repair_write.slot != "b" and _slot_sequence(dir, repair_write.slot) == 6, "corrupt_repair_write", "Write 6 must repair the remaining corrupt slot")
	_check(_slot_sequence(dir, "b") == 4 and FileAccess.get_file_as_string(dir.path_join("save_b.json")) == original_b, "corrupt_preserves_b", "Recover/repair must preserve original save_b bytes")

	var all_bad_dir: String = _prep_dir("all_corrupt")
	_write_raw(all_bad_dir.path_join("save_a.json"), "garbage")
	_write_raw(all_bad_dir.path_join("save_b.json"), "{}")
	var repo_bad: SaveRepository = SaveRepository.new()
	repo_bad.directory = all_bad_dir
	var corrupt_res: Dictionary = repo_bad.load_latest(catalog)
	_check(not corrupt_res.ok and corrupt_res.status == "CORRUPT", "all_corrupt_status", "Expected CORRUPT when all existing slots fail")


func _test_stale_unavailable_malformed_active(catalog: LevelCatalog, completed: Dictionary, active: Dictionary) -> void:
	var dir: String = _prep_dir("stale_active")
	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir

	var stale_active: Dictionary = active.duplicate(true)
	stale_active["content_version"] = int(stale_active.get("content_version", 1)) + 100
	_write_raw(dir.path_join("save_a.json"), _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 1,
		"completed": completed,
		"active": stale_active,
	}))
	var r1: Dictionary = repo.load_latest(catalog)
	_check(r1.ok and r1.completed.has("level_001") and r1.active.is_empty(), "stale_active_ignored", "Stale active content_version must be ignored without rejecting durable completed")

	dir = _prep_dir("unavailable_active")
	repo.directory = dir
	var unavailable_active: Dictionary = active.duplicate(true)
	unavailable_active["level_id"] = "level_unavailable_999"
	_write_raw(dir.path_join("save_b.json"), _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 2,
		"completed": completed,
		"active": unavailable_active,
	}))
	var r2: Dictionary = repo.load_latest(catalog)
	_check(r2.ok and r2.sequence == 3 and r2.get("migrated", false) and r2.get("intended_level_id", "invalid").is_empty() and r2.completed.has("level_001") and r2.active.is_empty(), "unavailable_active_ignored", "Unavailable level active must be ignored without rejecting durable completed")

	dir = _prep_dir("malformed_active")
	repo.directory = dir
	_write_raw(dir.path_join("save_c.json"), _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 3,
		"completed": completed,
		"active": "malformed_string_active",
	}))
	var r3: Dictionary = repo.load_latest(catalog)
	_check(r3.ok and r3.sequence == 4 and r3.get("migrated", false) and r3.get("intended_level_id", "invalid").is_empty() and r3.completed.has("level_001") and r3.active.is_empty(), "malformed_active_ignored", "Malformed non-dict active must be ignored without rejecting durable completed")


func _test_bounded_file_size(catalog: LevelCatalog, completed: Dictionary) -> void:
	var dir: String = _prep_dir("size_limit")
	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	_check(repo.write_result(1, completed, {}).ok, "size_seed", "Seed save should succeed")

	var huge_active: Dictionary = {"level_id": "level_001", "blob": "x".repeat(SaveRepository.LIMIT)}
	var stripped_write: Dictionary = repo.write_result(2, completed, huge_active)
	var stripped_bytes: String = FileAccess.get_file_as_string(dir.path_join("save_b.json"))
	_check(stripped_write.ok and not stripped_bytes.contains("blob"), "legacy_runtime_blob_not_written", "V2 write must strip transient oversized runtime state")
	var huge_durable: Dictionary = {}
	var historical: StorageCatalogWithHistory = StorageCatalogWithHistory.new()
	historical.available_level_ids = catalog.available_level_ids.duplicate()
	historical.entry_level_id = catalog.entry_level_id
	for i: int in range(1000, 2000):
		var id: String = "level_%d" % i
		historical.retired_level_ids.append(id)
		huge_durable[id] = {"stars": 1, "best_moves": 3}
	var oversize_write: Dictionary = repo.write_result(3, huge_durable, {}, historical)
	_check(not oversize_write.ok and oversize_write.status == "PAYLOAD_TOO_LARGE", "size_write_rejected", "Oversized durable write must fail")
	_check(not FileAccess.file_exists(dir.path_join("save_c.json")), "size_write_no_file", "Oversized durable write must not create a slot")

	_write_raw(dir.path_join("save_b.json"), " ".repeat(SaveRepository.LIMIT + 16))
	var loaded: Dictionary = repo.load_latest(catalog)
	_check(loaded.ok and loaded.sequence == 1 and loaded.status == "RECOVERED", "size_read_rejected_recovered", "Oversized slot on disk must be rejected without crashing, recovering save_a")


func _test_fault_injection(catalog: LevelCatalog, completed: Dictionary, active: Dictionary) -> void:
	var dir: String = _prep_dir("faults")
	var good_repo: SaveRepository = SaveRepository.new()
	good_repo.directory = dir
	_check(good_repo.write_result(1, completed, active).ok, "fault_seed", "Seed save seq 1 should succeed")

	var fail_write_repo: FailWriteTempRepo = FailWriteTempRepo.new()
	fail_write_repo.directory = dir
	var fw: Dictionary = fail_write_repo.write_result(2, completed, {})
	_check(not fw.ok and fw.status == "WRITE_FAILED", "fault_write_temp", "Expected WRITE_FAILED when _write_temp fails")
	_check(not FileAccess.file_exists(dir.path_join("save_b.json")) and not FileAccess.file_exists(dir.path_join("save_b.json.tmp")), "fault_write_clean_tmp", "No target or .tmp should remain after _write_temp failure")

	var fail_replace_repo: FailReplaceTempRepo = FailReplaceTempRepo.new()
	fail_replace_repo.directory = dir
	var fr: Dictionary = fail_replace_repo.write_result(2, completed, {})
	_check(not fr.ok and fr.status == "REPLACE_FAILED", "fault_replace_temp", "Expected REPLACE_FAILED when _replace_temp fails")
	_check(not FileAccess.file_exists(dir.path_join("save_b.json")) and not FileAccess.file_exists(dir.path_join("save_b.json.tmp")), "fault_replace_clean_tmp", "No target or .tmp should remain after _replace_temp failure")

	var loaded: Dictionary = good_repo.load_latest(catalog)
	_check(loaded.ok and loaded.status == "OK" and loaded.sequence == 1, "fault_prior_intact", "Prior valid save seq 1 must remain intact after faulted writes")


func _test_future_schema_blocks_and_no_fallback(catalog: LevelCatalog, completed: Dictionary, active: Dictionary) -> void:
	var future_only_dir: String = _prep_dir("future_only")
	var future_raw: String = JSON.stringify({
		"payload": {"save_schema_version": SaveRepository.SCHEMA + 1, "sequence": 10, "future_field": true},
		"checksum": "future-format-checksum",
	})
	_write_raw(future_only_dir.path_join("save_a.json"), future_raw)

	var r_future_before: SaveRepository = SaveRepository.new()
	r_future_before.directory = future_only_dir
	var w_before: Dictionary = r_future_before.write_result(11, completed, active)
	_check(not w_before.ok and w_before.status == "UNSUPPORTED_VERSION", "future_only_write_before_load", "Write before load must block on future schema")
	_check(FileAccess.get_file_as_string(future_only_dir.path_join("save_a.json")) == future_raw, "future_only_no_mutate_a", "Future save_a must not be mutated")
	_check(not FileAccess.file_exists(future_only_dir.path_join("save_b.json")), "future_only_no_write_b", "Must not write save_b when future blocked")

	var combo_dir: String = _prep_dir("future_plus_older")
	var older_raw: String = _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 5,
		"completed": completed,
		"active": active,
	})
	_write_raw(combo_dir.path_join("save_a.json"), older_raw)
	_write_raw(combo_dir.path_join("save_b.json"), future_raw)

	var reader: SaveRepository = SaveRepository.new()
	reader.directory = combo_dir
	var loaded: Dictionary = reader.load_latest(catalog)
	_check(not loaded.ok and loaded.status == "UNSUPPORTED_VERSION" and loaded.get("write_blocked", false), "future_plus_older_no_fallback", "Future+older must block read with ok=false and write_blocked=true")
	var w_after_load: Dictionary = reader.write_result(6, completed, {})
	_check(not w_after_load.ok and w_after_load.status == "UNSUPPORTED_VERSION", "future_plus_older_write_blocked", "Write after load must remain blocked")

	var writer_first: SaveRepository = SaveRepository.new()
	writer_first.directory = combo_dir
	var w_first: Dictionary = writer_first.write_result(6, completed, {})
	_check(not w_first.ok and w_first.status == "UNSUPPORTED_VERSION", "future_plus_older_write_before_load", "Fresh SaveRepository write before load must block when future+older exists")
	_check(not writer_first.write(7, completed, {}), "future_plus_older_write_bool_before_load", "write() before load must return false when future+older exists")

	_check(FileAccess.get_file_as_string(combo_dir.path_join("save_a.json")) == older_raw, "future_plus_older_a_unmutated", "Older save_a must remain unmutated")
	_check(FileAccess.get_file_as_string(combo_dir.path_join("save_b.json")) == future_raw, "future_plus_older_b_unmutated", "Future save_b must remain unmutated")
	_check(not FileAccess.file_exists(combo_dir.path_join("save_c.json")), "future_plus_older_no_c", "save_c must not be created")


func _test_invalid_durable_and_last_valid_preservation(catalog: LevelCatalog, completed: Dictionary) -> void:
	var dir: String = _prep_dir("invalid_durable_preserve")
	var bad_completed: Dictionary = {"level_001": {"stars": 2, "best_moves": 5}}
	var raw_a: String = _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 1,
		"completed": completed,
		"active": {},
	})
	_write_raw(dir.path_join("save_a.json"), raw_a)
	_write_raw(dir.path_join("save_b.json"), _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 2,
		"completed": bad_completed,
		"active": {},
	}))
	_write_raw(dir.path_join("save_c.json"), _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 3,
		"completed": bad_completed,
		"active": {},
	}))

	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	var loaded: Dictionary = repo.load_latest(catalog)
	_check(loaded.ok and loaded.status == "RECOVERED" and loaded.sequence == 2 and loaded.get("source_slot", "") == "a", "invalid_durable_load_a", "Recover valid save_a and migrate over an invalid slot")

	var w4: Dictionary = repo.write_result(4, completed, {})
	_check(w4.ok and w4.slot != "a", "invalid_durable_write_4", "write_result(4) must succeed without overwriting last valid save_a")
	_check(FileAccess.get_file_as_string(dir.path_join("save_a.json")) == raw_a, "invalid_durable_byte_identical_a", "save_a must remain byte-identical after writing over invalid newer B/C")

	var loaded_after: Dictionary = repo.load_latest(catalog)
	_check(loaded_after.ok and loaded_after.sequence == 4, "invalid_durable_load_4", "Expected sequence 4 loaded after preserving save_a")

	var bad_write: Dictionary = repo.write_result(5, bad_completed, {})
	_check(not bad_write.ok and bad_write.status == "INVALID_PAYLOAD", "invalid_durable_write_rejected", "Writing invalid durable completed must fail before writing")
	_check(FileAccess.get_file_as_string(dir.path_join("save_a.json")) == raw_a, "invalid_durable_reject_keeps_a", "Rejected invalid write must keep save_a byte-identical")
	_check(_slot_sequence(dir, str(w4.slot)) == 4, "invalid_durable_reject_keeps_written_slot", "Rejected invalid write must keep prior sequence 4 slot intact")

	var bad_write_with_cat: Dictionary = repo.write_result(5, bad_completed, {}, catalog)
	_check(not bad_write_with_cat.ok and bad_write_with_cat.status == "INVALID_PAYLOAD", "invalid_durable_write_rejected_catalog", "Writing invalid durable with explicit catalog must fail")

	var all_invalid_dir: String = _prep_dir("all_invalid_durable")
	var raw_bad_a: String = _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 1,
		"completed": bad_completed,
		"active": {},
	})
	var raw_bad_b: String = _make_envelope_json({
		"save_schema_version": 1,
		"sequence": 2,
		"completed": bad_completed,
		"active": {},
	})
	_write_raw(all_invalid_dir.path_join("save_a.json"), raw_bad_a)
	_write_raw(all_invalid_dir.path_join("save_b.json"), raw_bad_b)

	var repo_all_invalid: SaveRepository = SaveRepository.new()
	repo_all_invalid.directory = all_invalid_dir
	var loaded_bad: Dictionary = repo_all_invalid.load_latest(catalog)
	_check(not loaded_bad.ok and loaded_bad.status == "CORRUPT", "all_invalid_durable_corrupt", "Expected CORRUPT when all existing slots have invalid durable")
	var replace_attempt: Dictionary = repo_all_invalid.write_result(1, {}, {})
	_check(not replace_attempt.ok and replace_attempt.status == "CORRUPT", "all_invalid_no_silent_replace", "Must not silently replace existing invalid slots with new empty save")
	_check(FileAccess.get_file_as_string(all_invalid_dir.path_join("save_a.json")) == raw_bad_a, "all_invalid_a_untouched", "Invalid save_a must remain untouched")
	_check(FileAccess.get_file_as_string(all_invalid_dir.path_join("save_b.json")) == raw_bad_b, "all_invalid_b_untouched", "Invalid save_b must remain untouched")
	_check(not FileAccess.file_exists(all_invalid_dir.path_join("save_c.json")), "all_invalid_no_c_created", "Must not create save_c when existing slots are all invalid")

	var future_raw: String = JSON.stringify({
		"payload": {"save_schema_version": SaveRepository.SCHEMA + 1, "sequence": 10, "future_field": true},
		"checksum": "future-format-checksum",
	})
	_write_raw(all_invalid_dir.path_join("save_c.json"), future_raw)
	var future_attempt: Dictionary = repo_all_invalid.write_result(1, {}, {})
	_check(not future_attempt.ok and future_attempt.status == "UNSUPPORTED_VERSION", "all_invalid_plus_future_blocks", "Future-version protection must still win over corrupt slots")
	_check(FileAccess.get_file_as_string(all_invalid_dir.path_join("save_c.json")) == future_raw, "all_invalid_future_c_untouched", "Future save_c must remain untouched")
