extends SceneTree

func _initialize() -> void:
	var existing: Dictionary = LevelCatalog.load_catalog()
	assert(existing.ok)
	var catalog: LevelCatalog = existing.catalog
	var original: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tests/g5/g4_schema1_save.json"))
	var payload: Dictionary = original.payload.duplicate(true)
	var saves: SaveRepository = SaveRepository.new()
	saves.directory = "user://phase1_regression_only"
	assert(DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(saves.directory)) == OK)
	var valid: FileAccess = FileAccess.open(saves.directory.path_join("save_a.json"), FileAccess.WRITE)
	valid.store_string(JSON.stringify(original))
	valid.close()
	var control: Dictionary = saves.load_latest(catalog)
	assert(control.ok and control.completed.has("level_001"))
	payload.active.content_version = int(payload.active.content_version) + 100
	var envelope: Dictionary = {"payload": payload, "checksum": JSON.stringify(JSON.parse_string(JSON.stringify(payload, "", true)), "", true).sha256_text()}
	var stale: FileAccess = FileAccess.open(saves.directory.path_join("save_a.json"), FileAccess.WRITE)
	stale.store_string(JSON.stringify(envelope))
	stale.close()
	var disk_envelope: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(saves.directory.path_join("save_a.json")))
	assert(JSON.stringify(disk_envelope.payload, "", true).sha256_text() == disk_envelope.checksum)
	var failed: Dictionary = saves.load_latest(catalog)
	var old: Progression = Progression.new(catalog)
	assert(old.load_records(original.payload.completed))
	var rechecked: Dictionary = LevelCatalog.from_data({"schema_version":1,"entry_level_id":"level_002","available_level_ids":["level_002","level_001","level_003"]})
	assert(rechecked.ok)
	var revised: Progression = Progression.new(rechecked.catalog)
	var reorder_ok: bool = revised.load_records(original.payload.completed)
	var save_correct: bool = failed.ok and failed.completed.has("level_001") and not failed.get("active", {}).has("tubes")
	var prog_correct: bool = reorder_ok and revised.completed.has("level_001")
	print("BUG-SAVE-01 ", "PASS" if save_correct else "FAIL", " control=OK stale_active_status=", failed.status)
	print("BUG-PROG-02 ", "PASS" if prog_correct else "FAIL", " original_load=true reordered_load=", reorder_ok)
	quit(0 if save_correct and prog_correct else 1)
