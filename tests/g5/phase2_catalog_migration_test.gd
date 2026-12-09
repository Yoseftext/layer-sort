extends SceneTree

const FIXTURES_PATH: String = "res://tests/g5/p2_02_catalog_fixtures.json"

var checks: int = 0
var failures: int = 0
var _temp_dirs: Array[String] = []


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var fixtures: Dictionary = _load_fixtures()
	if not fixtures.is_empty():
		_test_schema_constant_and_shipped_catalog()
		_test_reorder_retire_insert_from_json(fixtures)
		_test_substantially_different_new_puzzle_from_json(fixtures)
		_test_replacement_end_to_end_from_json(fixtures)
		_test_no_save_provided_trust(fixtures)
		_test_invalid_catalog_metadata_rejection(fixtures)
		_test_overflow_and_non_finite_guards()
		await _test_optional_navigation_integration(fixtures)

	_cleanup_all_temp_dirs()
	print("P2_02_CATALOG_MIGRATION_TESTS status=%s checks=%d failures=%d" % ["PASS" if failures == 0 else "FAIL", checks, failures])
	quit(0 if failures == 0 else 1)


func _load_fixtures() -> Dictionary:
	var text: String = FileAccess.get_file_as_string(FIXTURES_PATH)
	check(not text.is_empty(), "fixture file readable")
	var parsed: Variant = JSON.parse_string(text)
	check(parsed is Dictionary, "fixture file parses as Dictionary")
	if not parsed is Dictionary:
		return {}
	return parsed as Dictionary


func _catalog_from_fixture(catalogs: Dictionary, name: String) -> LevelCatalog:
	var raw: Variant = catalogs.get(name)
	check(raw is Dictionary, "fixture catalog exists: " + name)
	var result: Dictionary = LevelCatalog.from_data(raw)
	check(bool(result.get("ok", false)), "fixture catalog valid: " + name)
	if not bool(result.get("ok", false)):
		return null
	return result.get("catalog") as LevelCatalog


func _make_temp_dir(tag: String) -> String:
	var dir_path: String = "user://p2_02_%s_%d_%d" % [tag, OS.get_process_id(), Time.get_ticks_usec()]
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir_path))
	_temp_dirs.append(dir_path)
	return dir_path


func _cleanup_all_temp_dirs() -> void:
	for dir_path: String in _temp_dirs:
		_remove_dir_recursive(ProjectSettings.globalize_path(dir_path))
	_temp_dirs.clear()


func _remove_dir_recursive(abs_dir: String) -> void:
	if not DirAccess.dir_exists_absolute(abs_dir):
		return
	var da: DirAccess = DirAccess.open(abs_dir)
	if da != null:
		da.list_dir_begin()
		var entry: String = da.get_next()
		while not entry.is_empty():
			if entry != "." and entry != "..":
				var child: String = abs_dir.path_join(entry)
				if da.current_is_dir():
					_remove_dir_recursive(child)
				else:
					DirAccess.remove_absolute(child)
			entry = da.get_next()
		da.list_dir_end()
	DirAccess.remove_absolute(abs_dir)


func _write_signed_envelope(path: String, payload: Dictionary) -> void:
	var serialized_payload: String = JSON.stringify(payload, "", true)
	var parsed: Variant = JSON.parse_string(serialized_payload)
	var canonical: String = JSON.stringify(parsed, "", true)
	var envelope: Dictionary = {"payload": payload, "checksum": canonical.sha256_text()}
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	file.store_string(JSON.stringify(envelope))
	file.flush()
	file.close()


func _typed_ids(items: Array) -> Array[String]:
	var result: Array[String] = []
	for item: Variant in items:
		result.append(String(item))
	return result


func _test_schema_constant_and_shipped_catalog() -> void:
	check(SaveRepository.SCHEMA == 2, "SaveRepository.SCHEMA remains 2")
	var loaded: Dictionary = LevelCatalog.load_catalog()
	check(bool(loaded.get("ok", false)), "shipped catalog.json loads cleanly")
	if not bool(loaded.get("ok", false)):
		return
	var catalog: LevelCatalog = loaded.get("catalog") as LevelCatalog
	check(catalog.entry_level_id == "level_001", "shipped catalog entry is level_001")
	check(catalog.available_level_ids.size() == 20, "shipped catalog has 20 levels")
	check(catalog.retired_level_ids.is_empty(), "shipped catalog has empty retired_level_ids")
	check(catalog.level_replacements.is_empty(), "shipped catalog has empty level_replacements")
	check(catalog.prior_unlocks.is_empty(), "shipped catalog has empty prior_unlocks")


func _test_reorder_retire_insert_from_json(fixtures: Dictionary) -> void:
	var catalogs: Dictionary = fixtures.get("catalogs", {}) as Dictionary

	# Reorder
	var reorder_cat: LevelCatalog = _catalog_from_fixture(catalogs, "reorder")
	if reorder_cat != null:
		var reorder_prog: Progression = Progression.new(reorder_cat)
		check(reorder_prog.load_records({
			"level_001": {"stars": 1, "best_moves": 4},
			"level_002": {"stars": 1, "best_moves": 6},
		}), "reorder loads prior wins")
		check(reorder_prog.completed_count() == 2 and reorder_prog.total_count() == 4, "reorder counts live completions")
		check(reorder_prog.is_unlocked("level_003") and not reorder_prog.is_unlocked("level_004"), "reorder successor unlocked and later locked")
		check(reorder_prog.best_moves_for("level_001") == 4 and reorder_prog.best_moves_for("level_002") == 6, "reorder preserves best_moves")

	# Retire (with string prior_unlocks form in JSON)
	var retire_cat: LevelCatalog = _catalog_from_fixture(catalogs, "retire")
	if retire_cat != null:
		check(retire_cat.retired_level_ids == _typed_ids(["level_002"]), "retire metadata parsed from JSON")
		check(retire_cat.prior_unlocks.get("level_003") == _typed_ids(["level_002"]), "string prior_unlocks normalized to Array[String]")
		var retire_prog: Progression = Progression.new(retire_cat)
		check(retire_prog.load_records({
			"level_001": {"stars": 1, "best_moves": 3},
			"level_002": {"stars": 1, "best_moves": 5},
		}), "retire loads historic retired record")
		check(retire_prog.is_completed("level_002") and retire_prog.is_retired("level_002"), "retired achievement kept and marked retired")
		check(retire_prog.retired_wins().has("level_002") and int(retire_prog.retired_wins()["level_002"]["best_moves"]) == 5, "retired_wins exposes historic record")
		check(retire_prog.completed_count() == 1 and not retire_prog.is_campaign_complete(), "retired win excluded from live count and campaign completion")
		check(retire_prog.is_unlocked("level_003") and not retire_prog.is_unlocked("level_004"), "retired win preserves unlock via prior_unlocks")
		check(not retire_prog.is_unlocked("level_002") and not retire_prog.record_win("level_002", 2), "retired level cannot be played or won")
		check(retire_prog.record_win("level_003", 7) and retire_prog.record_win("level_004", 8), "remaining live levels winnable")
		check(retire_prog.completed_count() == 3 and retire_prog.is_campaign_complete(), "campaign completes only on active levels")

	# Insert
	var insert_cat: LevelCatalog = _catalog_from_fixture(catalogs, "insert")
	if insert_cat != null:
		var insert_prog: Progression = Progression.new(insert_cat)
		check(insert_prog.load_records({"level_001": {"stars": 1, "best_moves": 3}}), "insert loads prior win")
		check(insert_prog.is_unlocked("level_001_b") and insert_prog.is_unlocked("level_002"), "insert unlocks inserted successor and keeps prior unlock")
		check(not insert_prog.is_unlocked("level_003"), "insert keeps unearned later level locked")
		check(insert_prog.completed_count() == 1, "insert does not invent completions")


func _test_substantially_different_new_puzzle_from_json(fixtures: Dictionary) -> void:
	var catalogs: Dictionary = fixtures.get("catalogs", {}) as Dictionary
	var saves: Dictionary = fixtures.get("saves", {}) as Dictionary
	var cat: LevelCatalog = _catalog_from_fixture(catalogs, "replace_new_puzzle")
	if cat == null:
		return
	check(cat.level_replacements.is_empty(), "substantially different puzzle does not use level_replacements")

	var dir: String = _make_temp_dir("new_puzzle")
	var v1_payload: Dictionary = (saves.get("v1_retired_new_puzzle") as Dictionary).duplicate(true)
	_write_signed_envelope(dir.path_join("save_a.json"), v1_payload)

	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	var res: Dictionary = repo.load_latest(cat)
	check(bool(res.get("ok", false)) and bool(res.get("migrated", false)), "retired+new puzzle v1 save migrates")

	var prog: Progression = Progression.new(cat)
	check(prog.load_records(res.get("completed")), "progression loads migrated records")
	check(prog.is_retired("level_002") and prog.retired_wins().has("level_002"), "old puzzle preserved as retired win")
	check(prog.is_unlocked("level_002_new") and prog.is_unlocked("level_003"), "unlocks preserved for both new replacement and downstream level")
	check(not prog.is_completed("level_002_new") and prog.best_moves_for("level_002_new") == 0, "new puzzle does NOT inherit old best_moves or completion")
	check(prog.completed_count() == 1 and not prog.is_campaign_complete(), "new puzzle still required for live campaign completion")
	check(prog.record_win("level_002_new", 9), "new puzzle can be won independently")
	check(prog.best_moves_for("level_002_new") == 9 and prog.completed_count() == 2, "new puzzle records its own best_moves")


func _test_replacement_end_to_end_from_json(fixtures: Dictionary) -> void:
	var catalogs: Dictionary = fixtures.get("catalogs", {}) as Dictionary
	var saves: Dictionary = fixtures.get("saves", {}) as Dictionary
	var cat: LevelCatalog = _catalog_from_fixture(catalogs, "replace_equivalent")
	if cat == null:
		return

	var dir: String = _make_temp_dir("replace_e2e")
	var v1_payload: Dictionary = (saves.get("v1_replace_and_retired") as Dictionary).duplicate(true)
	_write_signed_envelope(dir.path_join("save_a.json"), v1_payload)

	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	var migrated: Dictionary = repo.load_latest(cat)
	check(bool(migrated.get("ok", false)) and bool(migrated.get("migrated", false)), "replace v1 migrates to schema 2")
	check(int(migrated.get("schema_version", 0)) == 2 and int(migrated.get("sequence", 0)) == 5, "migrated sequence incremented to 5")
	check(String(migrated.get("intended_level_id", "")) == "level_002_v2", "v1 active level_002 resolves to replacement level_002_v2")
	check(migrated.get("prior_unlocked_ids") == _typed_ids(["level_001", "level_002_v2", "level_003"]), "recomputed prior_unlocked_ids uses replacement and retired prereq")

	var prog: Progression = Progression.new(cat)
	check(prog.load_records(migrated.get("completed")), "progression loads migrated replacement state")
	check(prog.completed_count() == 1, "replacement completion counted once (retired excluded)")
	check(prog.best_moves_for("level_002_v2") == 5, "replacement inherits equivalent best_moves")
	check(prog.retired_wins().has("level_000_old") and prog.retired_wins().has("level_002"), "historical wins preserved")
	check(not prog.record_win("level_002", 1), "old replaced ID refuses duplicate win")
	check(not prog.record_win("level_002_v2", 1), "replacement ID refuses duplicate entitlement")
	check(prog.best_moves_for("level_002_v2") == 5 and prog.completed_count() == 1, "no duplicate grant alters moves or count")

	# Idempotent Schema 2 reload
	var reloaded: Dictionary = repo.load_latest(cat)
	check(bool(reloaded.get("ok", false)) and not bool(reloaded.get("migrated", true)), "schema 2 reload is idempotent")
	check(int(reloaded.get("sequence", 0)) == 5, "idempotent reload keeps sequence 5")
	check(reloaded.get("completed") == migrated.get("completed"), "idempotent reload preserves completed exactly")
	check(reloaded.get("prior_unlocked_ids") == _typed_ids(["level_001", "level_002_v2", "level_003"]), "idempotent reload preserves unlocks")
	check(String(reloaded.get("intended_level_id", "")) == "level_002_v2", "idempotent reload preserves intended_level_id")

	# Write next result after replacement migration
	check(prog.record_win("level_003", 8), "unlocked successor level_003 winnable")
	var write_res: Dictionary = repo.write_result(6, prog.completed, {"intended_level_id": "level_004"}, cat)
	check(bool(write_res.get("ok", false)) and int(write_res.get("sequence", 0)) == 6, "write_result persists post-replacement win")
	var post_write: Dictionary = repo.load_latest(cat)
	check(bool(post_write.get("ok", false)) and int(post_write.get("sequence", 0)) == 6, "post-write reload succeeds")
	check(post_write.get("prior_unlocked_ids") == _typed_ids(["level_001", "level_002_v2", "level_003", "level_004"]), "post-write unlocks include level_004")

	# Schema 2 compatibility with earned replaced ID and purely retired ID in prior_unlocked_ids
	var compat_dir: String = _make_temp_dir("compat_replaced")
	_write_signed_envelope(compat_dir.path_join("save_a.json"), (saves.get("v2_earned_replaced_compat") as Dictionary).duplicate(true))
	var compat_repo: SaveRepository = SaveRepository.new()
	compat_repo.directory = compat_dir
	var compat_res: Dictionary = compat_repo.load_latest(cat)
	check(bool(compat_res.get("ok", false)), "schema 2 with earned replaced ID in prior_unlocked_ids accepted")
	check(compat_res.get("prior_unlocked_ids") == _typed_ids(["level_001", "level_002_v2", "level_003"]), "replaced ID stripped and normalized in recomputed prior_unlocked_ids")
	check(String(compat_res.get("intended_level_id", "")) == "level_002_v2", "schema 2 intended_level_id resolves replacement")

	var retired_compat_dir: String = _make_temp_dir("compat_retired")
	_write_signed_envelope(retired_compat_dir.path_join("save_a.json"), (saves.get("v2_purely_retired_prior_compat") as Dictionary).duplicate(true))
	var retired_compat_repo: SaveRepository = SaveRepository.new()
	retired_compat_repo.directory = retired_compat_dir
	var retired_compat_res: Dictionary = retired_compat_repo.load_latest(cat)
	check(bool(retired_compat_res.get("ok", false)), "schema 2 with purely retired ID in prior_unlocked_ids tolerated")
	check(retired_compat_res.get("prior_unlocked_ids") == _typed_ids(["level_001", "level_003"]), "purely retired ID stripped from recomputed prior_unlocked_ids")
	check(String(retired_compat_res.get("intended_level_id", "")) == "level_003", "retired prereq preserves intended_level_id level_003")


func _test_no_save_provided_trust(fixtures: Dictionary) -> void:
	var catalogs: Dictionary = fixtures.get("catalogs", {}) as Dictionary
	var saves: Dictionary = fixtures.get("saves", {}) as Dictionary
	var cat: LevelCatalog = _catalog_from_fixture(catalogs, "replace_equivalent")
	if cat == null:
		return

	# Forged prior_unlocked_ids claiming unearned replaced ID level_002
	var forged_rep_dir: String = _make_temp_dir("forged_replaced")
	_write_signed_envelope(forged_rep_dir.path_join("save_a.json"), (saves.get("v2_forged_replaced_unlock") as Dictionary).duplicate(true))
	var forged_rep_repo: SaveRepository = SaveRepository.new()
	forged_rep_repo.directory = forged_rep_dir
	var forged_rep_res: Dictionary = forged_rep_repo.load_latest(cat)
	check(not bool(forged_rep_res.get("ok", true)) and String(forged_rep_res.get("status", "")) == "CORRUPT", "forged prior_unlocked_ids for unearned replaced ID rejected as CORRUPT")

	# Forged prior_unlocked_ids claiming unearned active level_004
	var forged_dir: String = _make_temp_dir("forged_unlock")
	_write_signed_envelope(forged_dir.path_join("save_a.json"), (saves.get("v2_forged_prior_unlocks") as Dictionary).duplicate(true))
	var forged_repo: SaveRepository = SaveRepository.new()
	forged_repo.directory = forged_dir
	var forged_res: Dictionary = forged_repo.load_latest(cat)
	check(not bool(forged_res.get("ok", true)) and String(forged_res.get("status", "")) == "CORRUPT", "forged prior_unlocked_ids rejected as CORRUPT")

	# Schema 2 payloads attempting to supply catalog metadata or extra keys
	var meta_cases: Array = saves.get("v2_save_meta_injection_cases", []) as Array
	for idx: int in range(meta_cases.size()):
		var payload: Dictionary = (meta_cases[idx] as Dictionary).duplicate(true)
		var dir: String = _make_temp_dir("meta_inject_%d" % idx)
		_write_signed_envelope(dir.path_join("save_a.json"), payload)
		var repo: SaveRepository = SaveRepository.new()
		repo.directory = dir
		var res: Dictionary = repo.load_latest(cat)
		check(not bool(res.get("ok", true)) and String(res.get("status", "")) == "CORRUPT", "schema 2 payload with metadata/extra key rejected: case %d" % idx)

	# Schema 1 payload attempting to supply forged retired_level_ids metadata
	var v1_forged_dir: String = _make_temp_dir("v1_forged_meta")
	_write_signed_envelope(v1_forged_dir.path_join("save_a.json"), {
		"save_schema_version": 1,
		"sequence": 1,
		"completed": {"level_999_forged": {"stars": 1, "best_moves": 2}},
		"retired_level_ids": ["level_999_forged"],
		"active": {},
	})
	var v1_forged_repo: SaveRepository = SaveRepository.new()
	v1_forged_repo.directory = v1_forged_dir
	var v1_forged_res: Dictionary = v1_forged_repo.load_latest(cat)
	check(not bool(v1_forged_res.get("ok", true)) and String(v1_forged_res.get("status", "")) == "CORRUPT", "schema 1 save-provided retired_level_ids not trusted")


func _test_invalid_catalog_metadata_rejection(fixtures: Dictionary) -> void:
	var invalid_cases: Array = fixtures.get("invalid_catalogs", []) as Array
	for entry_var: Variant in invalid_cases:
		var entry: Dictionary = entry_var as Dictionary
		var case_name: String = String(entry.get("name", ""))
		var expected_error: String = String(entry.get("expected_error", ""))
		var res: Dictionary = LevelCatalog.from_data(entry.get("data"))
		check(not bool(res.get("ok", true)), "invalid catalog rejected: " + case_name)
		check(String(res.get("error", "")) == expected_error, "expected error %s for %s (got %s)" % [expected_error, case_name, String(res.get("error", ""))])

	# Non-JSON-literal cases: non-dict root, NAN/INF schema_version, oversized metadata bounds
	for non_dict: Variant in [null, [], "catalog", 1]:
		var non_dict_res: Dictionary = LevelCatalog.from_data(non_dict)
		check(not bool(non_dict_res.get("ok", true)) and String(non_dict_res.get("error", "")) == "INVALID_CATALOG", "non-dict catalog root rejected")

	for bad_ver: Variant in [NAN, INF, -INF]:
		var ver_res: Dictionary = LevelCatalog.from_data({
			"schema_version": bad_ver,
			"entry_level_id": "level_001",
			"available_level_ids": ["level_001"],
		})
		check(not bool(ver_res.get("ok", true)) and String(ver_res.get("error", "")) == "INVALID_CATALOG_SCHEMA", "non-finite schema_version rejected")

	var too_many_retired: Array[String] = []
	for i: int in range(257):
		too_many_retired.append("level_ret_%d" % i)
	var retired_size_res: Dictionary = LevelCatalog.from_data({
		"schema_version": 1,
		"entry_level_id": "level_001",
		"available_level_ids": ["level_001"],
		"retired_level_ids": too_many_retired,
	})
	check(not bool(retired_size_res.get("ok", true)) and String(retired_size_res.get("error", "")) == "INVALID_RETIRED_IDS", "oversized retired_level_ids rejected")

	var too_many_prereqs: Array[String] = []
	for i: int in range(65):
		too_many_prereqs.append("level_pre_%d" % i)
	var prereq_size_res: Dictionary = LevelCatalog.from_data({
		"schema_version": 1,
		"entry_level_id": "level_001",
		"available_level_ids": ["level_001", "level_002"],
		"retired_level_ids": too_many_prereqs,
		"prior_unlocks": {"level_002": too_many_prereqs},
	})
	check(not bool(prereq_size_res.get("ok", true)) and String(prereq_size_res.get("error", "")) == "INVALID_PRIOR_UNLOCKS", "oversized prior_unlocks prereq list rejected")


func _test_overflow_and_non_finite_guards() -> void:
	check(not Progression._positive_integer(1e30), "huge float 1e30 rejected by Progression._positive_integer")
	check(Progression._positive_integer(1000000000.0), "bound 1000000000.0 accepted by Progression._positive_integer")
	check(not Progression._positive_integer(1000000001.0), "over-bound 1000000001.0 rejected by Progression._positive_integer")
	check(not Progression._positive_integer(NAN), "NAN rejected by Progression._positive_integer")
	check(not Progression._positive_integer(INF), "INF rejected by Progression._positive_integer")

	var cat_res: Dictionary = LevelCatalog.from_data({
		"schema_version": 1,
		"entry_level_id": "level_001",
		"available_level_ids": ["level_001"],
	})
	check(bool(cat_res.get("ok", false)), "minimal catalog for overflow guard test")
	var prog: Progression = Progression.new(cat_res.get("catalog") as LevelCatalog)
	check(not prog.load_records({"level_001": {"stars": 1, "best_moves": 1e30}}), "1e30 best_moves rejected cleanly")


func _test_optional_navigation_integration(fixtures: Dictionary) -> void:
	if not ResourceLoader.exists("res://scenes/navigation/root.tscn"):
		check(true, "optional NavigationCoordinator integration skipped when scene absent")
		return
	var scene: PackedScene = load("res://scenes/navigation/root.tscn") as PackedScene
	if scene == null:
		check(true, "optional NavigationCoordinator integration skipped when scene import absent")
		return

	var catalogs: Dictionary = fixtures.get("catalogs", {}) as Dictionary
	var cat: LevelCatalog = _catalog_from_fixture(catalogs, "nav_retired")
	if cat == null:
		return

	var nav_dir: String = _make_temp_dir("nav_p2_02")
	_write_signed_envelope(nav_dir.path_join("save_a.json"), {
		"save_schema_version": 2,
		"sequence": 1,
		"completed": {
			"level_000_old": {"stars": 1, "best_moves": 2},
			"level_001": {"stars": 1, "best_moves": 3},
		},
		"prior_unlocked_ids": ["level_001", "level_002"],
		"intended_level_id": "level_002",
	})
	var saves: SaveRepository = SaveRepository.new()
	saves.directory = nav_dir

	var nav: NavigationCoordinator = scene.instantiate() as NavigationCoordinator
	nav.set("_catalog", cat)
	nav.set("_saves", saves)
	root.add_child(nav)
	await create_timer(0.65).timeout

	var home: HomeScreen = nav.current_screen() as HomeScreen
	var nav_prog: Progression = nav.get("_progression") as Progression
	check(home != null and not home.campaign_complete, "NavigationCoordinator honors JSON catalog retired exclusion")
	check(nav_prog != null and nav_prog.is_unlocked("level_002") and nav_prog.completed_count() == 1, "NavigationCoordinator progression uses JSON catalog metadata")
	nav.queue_free()
	await process_frame


func check(value: bool, test_name: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error("P2_02_FAIL " + test_name)
