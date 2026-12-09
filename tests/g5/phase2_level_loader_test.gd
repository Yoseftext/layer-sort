extends SceneTree

## Run: godot --headless --path . --script res://tests/g5/phase2_level_loader_test.gd
var checks: int = 0
var failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _check(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr("P2_01_FAIL: " + label)


func _run() -> void:
	var catalog_res: Dictionary = LevelCatalog.load_catalog()
	_check(catalog_res.ok, "catalog loads")
	if not catalog_res.ok:
		print("P2_01_LEVEL_LOADER_TESTS status=FAIL checks=%d failures=%d" % [checks, failures])
		quit(1)
		return
	var catalog: LevelCatalog = catalog_res.catalog
	var fixtures: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://tests/campaign/solutions.json"))
	_check(fixtures is Dictionary, "solutions fixture parses")
	if fixtures is Dictionary:
		_test_shipped_catalog(catalog)
		_test_schema_equivalence(fixtures)
		_test_content_version_bounds()
		_test_negative_rejections(catalog)
		_test_save_schema2_compatibility(catalog)
	print("P2_01_LEVEL_LOADER_TESTS status=%s checks=%d failures=%d" % ["PASS" if failures == 0 else "FAIL", checks, failures])
	quit(0 if failures == 0 else 1)


func _test_shipped_catalog(catalog: LevelCatalog) -> void:
	_check(catalog.available_level_ids.size() == 20, "exact 20-level catalog")
	var classic_count: int = 0
	var circuit_count: int = 0
	for number: int in range(1, 21):
		var id: String = "level_%03d" % number
		var via_catalog: Dictionary = LevelLoader.load_from_catalog(catalog, id)
		var via_file: Dictionary = LevelLoader.read_file(catalog.path_for(id))
		_check(via_catalog.ok and via_file.ok, "shipped level loads via catalog and file " + id)
		if not via_catalog.ok or not via_file.ok:
			continue
		var state: GameState = via_catalog.state
		_check(via_catalog.schema_version == 1, "shipped schema_version is 1 " + id)
		_check(via_catalog.puzzle_id == id and state.level_id == id and state.puzzle_id == id, "puzzle_id matches " + id)
		_check(state.content_version == 1, "shipped content_version is 1 " + id)
		_check(via_catalog.layout == {"mode": "auto"} and via_file.layout == {"mode": "auto"}, "normalized auto layout " + id)
		_check(state.identity() == via_file.state.identity(), "catalog and file states match " + id)
		_check(via_catalog.palette == via_file.palette, "catalog and file palettes match " + id)
		if state.circuit.is_empty():
			classic_count += 1
		else:
			circuit_count += 1
	_check(classic_count == 17 and circuit_count == 3, "17 Classic and 3 Circuit shipped levels")


func _test_schema_equivalence(fixtures: Dictionary) -> void:
	for id: String in ["level_001", "level_019"]:
		var raw_v1: Dictionary = _read_level_json(id)
		var raw_v2_omitted: Dictionary = _to_schema2(raw_v1, false)
		var raw_v2_explicit: Dictionary = _to_schema2(raw_v1, true)
		var res_v1: Dictionary = LevelLoader.from_data(raw_v1)
		var res_v2_omitted: Dictionary = LevelLoader.from_data(raw_v2_omitted)
		var res_v2_explicit: Dictionary = LevelLoader.from_data(raw_v2_explicit)
		_check(res_v1.ok and res_v2_omitted.ok and res_v2_explicit.ok, "Schema 1 and 2 variants load " + id)
		if not res_v1.ok or not res_v2_omitted.ok or not res_v2_explicit.ok:
			continue
		_check(res_v1.schema_version == 1 and res_v2_omitted.schema_version == 2 and res_v2_explicit.schema_version == 2, "reported schema_version " + id)
		var s1: GameState = res_v1.state
		var copied: GameState = res_v2_explicit.state.copy()
		_check(copied.puzzle_id == copied.level_id and copied.puzzle_id == id, "GameState.puzzle_id getter matches level_id " + id)
		for variant: Dictionary in [res_v2_omitted, res_v2_explicit]:
			var sv2: GameState = variant.state
			_check(sv2.identity() == s1.identity(), "identical state identity across schemas " + id)
			_check(variant.puzzle_id == res_v1.puzzle_id and sv2.puzzle_id == s1.puzzle_id, "identical puzzle_id " + id)
			_check(sv2.content_version == s1.content_version and sv2.capacity == s1.capacity, "identical version and capacity " + id)
			_check(_tube_layers(sv2) == _tube_layers(s1), "identical tube layers " + id)
			_check(sv2.circuit == s1.circuit, "identical circuit definition " + id)
			_check(variant.palette == res_v1.palette, "identical palette " + id)
			_check(variant.layout == {"mode": "auto"} and res_v1.layout == {"mode": "auto"}, "normalized auto layout " + id)
		var solution: Array = fixtures[id].solution
		var final_v1: String = _replay_to_win(s1, solution, id == "level_019", id + " v1")
		var final_v2_o: String = _replay_to_win(res_v2_omitted.state, solution, id == "level_019", id + " v2_omitted")
		var final_v2_e: String = _replay_to_win(res_v2_explicit.state, solution, id == "level_019", id + " v2_explicit")
		_check(final_v1 == final_v2_o and final_v1 == final_v2_e, "identical replay win identity across schemas " + id)


func _replay_to_win(initial: GameState, solution: Array, is_circuit: bool, label: String) -> String:
	var session: GameSession = GameSession.new(initial)
	if is_circuit:
		var blocked_move: Dictionary = session.submit(1, 4)
		_check(not blocked_move.ok, "circuit gate initially blocks pour " + label)
	var saw_open: bool = false
	for pair: Array in solution:
		var move: Dictionary = session.submit(int(pair[0]), int(pair[1]))
		_check(move.ok, "replay move succeeds " + label)
		if not move.ok:
			break
		if is_circuit and session.snapshot().circuit_open:
			saw_open = true
		session.finish_animation()
	var final_state: GameState = session.snapshot()
	if is_circuit:
		_check(saw_open and final_state.circuit_open, "circuit latch activates and persists " + label)
	_check(WinRules.is_won(final_state), "replay reaches win " + label)
	return final_state.identity()


func _test_content_version_bounds() -> void:
	var raw_v1: Dictionary = _read_level_json("level_001")
	var raw_v2: Dictionary = _to_schema2(raw_v1, true)
	for base: Dictionary in [raw_v1, raw_v2]:
		var schema_tag: String = "v" + str(base.schema_version)
		for good_ver: Variant in [1, 2, 100, 1.0]:
			var candidate: Dictionary = base.duplicate(true)
			candidate.content_version = good_ver
			var res: Dictionary = LevelLoader.from_data(candidate)
			_check(res.ok and res.state.content_version == int(good_ver), "valid content_version %s (%s)" % [str(good_ver), schema_tag])
		for bad_ver: Variant in [0, -1, 101, 999, 1.5, "1", true, null, INF, NAN, 1e30]:
			var candidate: Dictionary = base.duplicate(true)
			candidate.content_version = bad_ver
			_check(not LevelLoader.from_data(candidate).ok, "reject content_version %s (%s)" % [str(bad_ver), schema_tag])


func _test_negative_rejections(catalog: LevelCatalog) -> void:
	var raw_v1: Dictionary = _read_level_json("level_001")
	var raw_v1_circuit: Dictionary = _read_level_json("level_019")
	var raw_v2_omitted: Dictionary = _to_schema2(raw_v1, false)
	var raw_v2_explicit: Dictionary = _to_schema2(raw_v1, true)

	for bad_schema: Variant in [0, 3, 99, "2", 1.5, true, false, null, -1, INF, NAN]:
		var candidate: Dictionary = raw_v2_omitted.duplicate(true)
		candidate.schema_version = bad_schema
		_check(not LevelLoader.from_data(candidate).ok, "reject schema_version " + str(bad_schema))

	for key: String in raw_v1.keys():
		var missing_v1: Dictionary = raw_v1.duplicate(true)
		missing_v1.erase(key)
		_check(not LevelLoader.from_data(missing_v1).ok, "reject v1 missing " + key)
	for key: String in raw_v2_omitted.keys():
		var missing_v2: Dictionary = raw_v2_omitted.duplicate(true)
		missing_v2.erase(key)
		_check(not LevelLoader.from_data(missing_v2).ok, "reject v2 missing " + key)

	var v1_with_puzzle_id: Dictionary = raw_v1.duplicate(true)
	v1_with_puzzle_id["puzzle_id"] = "level_001"
	_check(not LevelLoader.from_data(v1_with_puzzle_id).ok, "reject v1 with puzzle_id")
	var v1_with_layout: Dictionary = raw_v1.duplicate(true)
	v1_with_layout["layout"] = {"mode": "auto"}
	_check(not LevelLoader.from_data(v1_with_layout).ok, "reject v1 with layout")
	var v1_with_extra: Dictionary = raw_v1.duplicate(true)
	v1_with_extra["extra"] = 1
	_check(not LevelLoader.from_data(v1_with_extra).ok, "reject v1 with extra field")

	var v2_with_level_id: Dictionary = raw_v2_omitted.duplicate(true)
	v2_with_level_id["level_id"] = "level_001"
	_check(not LevelLoader.from_data(v2_with_level_id).ok, "reject v2 with level_id")
	var v2_with_unknown: Dictionary = raw_v2_omitted.duplicate(true)
	v2_with_unknown["unknown"] = 1
	_check(not LevelLoader.from_data(v2_with_unknown).ok, "reject v2 with unknown field")
	var v2_layout_and_extra: Dictionary = raw_v2_explicit.duplicate(true)
	v2_layout_and_extra["unknown"] = 1
	_check(not LevelLoader.from_data(v2_layout_and_extra).ok, "reject v2 with layout and unknown field")

	var max_len_id: String = "a".repeat(64)
	var v2_max_id: Dictionary = raw_v2_omitted.duplicate(true)
	v2_max_id.puzzle_id = max_len_id
	_check(LevelLoader.from_data(v2_max_id).ok, "accept 64-char valid identifier")
	for bad_id: Variant in ["", "../escape", "level-001", "123", 123, null, "a".repeat(65)]:
		var bad_v1: Dictionary = raw_v1.duplicate(true)
		bad_v1.level_id = bad_id
		_check(not LevelLoader.from_data(bad_v1).ok, "reject v1 invalid id " + str(bad_id))
		var bad_v2: Dictionary = raw_v2_omitted.duplicate(true)
		bad_v2.puzzle_id = bad_id
		_check(not LevelLoader.from_data(bad_v2).ok, "reject v2 invalid id " + str(bad_id))

	var bad_layouts: Array = [
		null,
		"null",
		"auto",
		[],
		123,
		{},
		{"mode": "custom"},
		{"mode": 1},
		{"mode": "auto", "x": 1},
		{"mode": "auto", "positions": []},
	]
	for bad_layout: Variant in bad_layouts:
		var candidate: Dictionary = raw_v2_explicit.duplicate(true)
		candidate.layout = bad_layout
		_check(not LevelLoader.from_data(candidate).ok, "reject invalid layout " + str(bad_layout))

	_test_board_and_mechanic_rejections(raw_v1, raw_v1_circuit, raw_v2_explicit)
	_test_path_and_catalog_rejections(catalog, raw_v2_explicit)


func _test_board_and_mechanic_rejections(raw_v1: Dictionary, raw_v1_circuit: Dictionary, raw_v2: Dictionary) -> void:
	for bad_cap: Variant in [3, 5, "4", 4.5, true, 1e30]:
		var bad: Dictionary = raw_v2.duplicate(true)
		bad.capacity = bad_cap
		_check(not LevelLoader.from_data(bad).ok, "reject invalid capacity " + str(bad_cap))

	for bad_pal: Variant in [["a"], ["a", "b", "c", "d", "e", "f", "g"], ["a", "a"], ["a", ""], ["a", "b".repeat(33)], [1, "b"]]:
		var bad: Dictionary = raw_v2.duplicate(true)
		bad.palette = bad_pal
		_check(not LevelLoader.from_data(bad).ok, "reject invalid palette")

	for bad_tubes: Variant in [
		[[0, 0, 0, 0], []],
		[[0, 1, 2, 0], [1, 2, 0, 1], [2, 0, 1, 2], [], [], [], []],
		[[0, 1, 2, 0, 0], [1, 2, 0, 1], [2, 0, 1, 2], [], []],
		["tube", [1, 2, 0, 1], [2, 0, 1, 2], [], []],
		[[0, 1, 2, 0], [1, 2, 0, 1], [2, 0, 1, 2]],
		[[0, 1, 2, 0], [1, 2, 0, 1], [2, 0, 1, 2], [], [], []],
		[[0, 1, 2, 1], [1, 2, 0, 1], [2, 0, 1, 2], [], []],
	]:
		var bad: Dictionary = raw_v2.duplicate(true)
		bad.tubes_bottom_to_top = bad_tubes
		_check(not LevelLoader.from_data(bad).ok, "reject invalid tubes/empty/conservation")

	for bad_colour: Variant in [-1, 3, 0.5, "0", true, INF, NAN]:
		var bad: Dictionary = raw_v2.duplicate(true)
		bad.tubes_bottom_to_top[0][0] = bad_colour
		_check(not LevelLoader.from_data(bad).ok, "reject invalid colour " + str(bad_colour))

	var bad_mech_type: Dictionary = raw_v2.duplicate(true)
	bad_mech_type.mechanics = "circuit"
	_check(not LevelLoader.from_data(bad_mech_type).ok, "reject non-array mechanics")

	var bad_mech_name: Dictionary = raw_v2.duplicate(true)
	bad_mech_name.mechanics = ["circuit"]
	_check(not LevelLoader.from_data(bad_mech_name).ok, "reject unsupported mechanic entry")

	var bad_circuit_ver: Dictionary = _to_schema2(raw_v1_circuit, true)
	bad_circuit_ver.mechanics[0].version = 2
	_check(not LevelLoader.from_data(bad_circuit_ver).ok, "reject circuit version 2")

	var bad_circuit_self: Dictionary = _to_schema2(raw_v1_circuit, true)
	bad_circuit_self.mechanics[0].gate_tube = bad_circuit_self.mechanics[0].sensor_tube
	_check(not LevelLoader.from_data(bad_circuit_self).ok, "reject sensor_tube == gate_tube")

	var active_sensor: Dictionary = _to_schema2(raw_v1_circuit, true)
	active_sensor.mechanics[0].target_colour = active_sensor.tubes_bottom_to_top[0].back()
	_check(not LevelLoader.from_data(active_sensor).ok, "reject initially active sensor")

	var already_solved: Dictionary = {
		"schema_version": 2,
		"puzzle_id": "level_001",
		"content_version": 1,
		"capacity": 4,
		"palette": ["a", "b"],
		"tubes_bottom_to_top": [[0, 0, 0, 0], [1, 1, 1, 1], []],
		"mechanics": [],
	}
	_check(not LevelLoader.from_data(already_solved).ok, "reject already solved v2")
	_check(not LevelLoader.from_data("{truncated").ok, "reject non-dictionary root")
	var valid_res: Dictionary = LevelLoader.from_data(raw_v1)
	_check(valid_res.ok and not valid_res.has("error"), "valid v1 has no error")


func _test_path_and_catalog_rejections(catalog: LevelCatalog, raw_v2: Dictionary) -> void:
	for bad_path: String in [
		"",
		"user://level_001.json",
		"res://tests/level_001.json",
		"res://content/levels/level_../level_001.json",
		"res://content/levels/catalog.json",
		"res://content/levels/level_001.txt",
		"res://content/levels/level_bad-id.json",
		"res://content/levels/level_999.json",
	]:
		_check(not LevelLoader.read_file(bad_path).ok, "reject untrusted/missing path " + bad_path)

	var mismatch_data: Dictionary = LevelLoader.from_data(raw_v2, "level_002")
	_check(not mismatch_data.ok and mismatch_data.error == "CATALOG_ID_MISMATCH", "reject data catalog id mismatch")
	var mismatch_file: Dictionary = LevelLoader.read_file("res://content/levels/level_001.json", "level_002")
	_check(not mismatch_file.ok and mismatch_file.error == "CATALOG_ID_MISMATCH", "reject file catalog id mismatch")
	var missing_cat: Dictionary = LevelLoader.load_from_catalog(catalog, "level_999")
	_check(not missing_cat.ok and missing_cat.error == "CATALOG_ID_MISMATCH", "reject missing catalog level")
	var null_cat: Dictionary = LevelLoader.load_from_catalog(null, "level_001")
	_check(not null_cat.ok and null_cat.error == "CATALOG_ID_MISMATCH", "reject null catalog")
	var invalid_cat_id: Dictionary = LevelLoader.load_from_catalog(catalog, "bad-id")
	_check(not invalid_cat_id.ok and invalid_cat_id.error == "CATALOG_ID_MISMATCH", "reject invalid catalog level id")


func _test_save_schema2_compatibility(catalog: LevelCatalog) -> void:
	_check(SaveRepository.SCHEMA == 2, "SaveRepository remains Schema 2")
	var saves: SaveRepository = SaveRepository.new()
	saves.directory = "user://p2_01_save_test_%d_%d" % [int(Time.get_unix_time_from_system()), Time.get_ticks_usec()]
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(saves.directory))
	var fixture_bytes: String = FileAccess.get_file_as_string("res://tests/g5/g4_schema1_save.json")
	var slot_a: FileAccess = FileAccess.open(saves.directory.path_join("save_a.json"), FileAccess.WRITE)
	_check(slot_a != null, "open temp save slot a")
	if slot_a != null:
		slot_a.store_string(fixture_bytes)
		slot_a.close()
	var loaded: Dictionary = saves.load_latest(catalog)
	_check(loaded.ok and loaded.migrated and loaded.schema_version == 2, "Schema 1 fixture migrates to Save Schema 2")
	_check(loaded.sequence == 2 and loaded.intended_level_id == "level_001" and loaded.completed.has("level_001"), "migrated Save Schema 2 preserves progress and intended level")

	var write_res: Dictionary = saves.write_result(3, loaded.completed, {"intended_level_id": "level_002"}, catalog)
	_check(write_res.ok, "Save Schema 2 write succeeds")
	var reloaded: Dictionary = saves.load_latest(catalog)
	_check(reloaded.ok and reloaded.sequence == 3 and reloaded.intended_level_id == "level_002", "Save Schema 2 reloads written state")

	var classic_active: Dictionary = {
		"level_id": "level_001",
		"content_version": 1,
		"move_count": 0,
		"tubes": [[0, 1, 2, 0], [1, 2, 0, 1], [2, 0, 1, 2], [], []],
	}
	_check(saves._valid_active(classic_active, catalog), "_valid_active accepts matching Classic content_version")
	classic_active.content_version = 2
	_check(not saves._valid_active(classic_active, catalog), "_valid_active rejects mismatched Classic content_version")

	var circuit_raw: Dictionary = _read_level_json("level_019")
	var circuit_active: Dictionary = {
		"level_id": "level_019",
		"content_version": 1,
		"move_count": 0,
		"tubes": circuit_raw.tubes_bottom_to_top,
		"circuit_open": false,
	}
	_check(saves._valid_active(circuit_active, catalog), "_valid_active accepts matching Circuit content_version")
	circuit_active.content_version = 2
	_check(not saves._valid_active(circuit_active, catalog), "_valid_active rejects mismatched Circuit content_version")

	for slot: String in SaveRepository.SLOTS:
		var slot_path: String = saves.directory.path_join("save_" + slot + ".json")
		if FileAccess.file_exists(slot_path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(slot_path))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(saves.directory))


func _read_level_json(id: String) -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string("res://content/levels/" + id + ".json"))


func _to_schema2(raw_v1: Dictionary, include_layout: bool) -> Dictionary:
	var result: Dictionary = raw_v1.duplicate(true)
	result["schema_version"] = 2
	result["puzzle_id"] = result["level_id"]
	result.erase("level_id")
	if include_layout:
		result["layout"] = {"mode": "auto"}
	return result


func _tube_layers(state: GameState) -> Array:
	var rows: Array = []
	for tube: TubeModel in state.tubes:
		rows.append(tube.layers.duplicate())
	return rows
