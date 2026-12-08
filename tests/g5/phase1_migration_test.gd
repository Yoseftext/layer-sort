extends SceneTree

class SyntheticCatalogWithMeta extends LevelCatalog:
	var retired_level_ids: Array[String] = []
	var level_replacements: Dictionary = {}
	var prior_unlocks: Dictionary = {}

class FailingWriteSaveRepository extends SaveRepository:
	var fail_writes: bool = true

	func _write_temp(path: String, contents: String) -> bool:
		if fail_writes:
			return false
		return super._write_temp(path, contents)

class FailingReplaceSaveRepository extends SaveRepository:
	var fail_replace: bool = true

	func _replace_temp(temporary: String, target: String) -> bool:
		if fail_replace:
			return false
		return super._replace_temp(temporary, target)

const FIXTURE_PATH: String = "res://tests/g5/g4_schema1_save.json"
const LEVEL1_SOLUTION: Array[Vector2i] = [
	Vector2i(0, 3), Vector2i(2, 0), Vector2i(1, 2), Vector2i(1, 3), Vector2i(0, 1),
	Vector2i(2, 0), Vector2i(2, 3), Vector2i(1, 2), Vector2i(0, 1), Vector2i(0, 3),
]

var checks: int = 0
var failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var loaded_catalog: Dictionary = LevelCatalog.load_catalog()
	check(loaded_catalog.ok, "production catalog loads")
	var catalog: LevelCatalog = loaded_catalog.catalog

	_test_real_v1_fixture_migration_and_byte_preservation(catalog)
	_test_three_copy_rotation_preserves_newest_v1(catalog)
	_test_future_valid_and_old_blocked(catalog)
	_test_migration_failure_retry_and_idempotence(catalog)
	_test_durable_unlock_rights_and_no_runtime_board_restore(catalog)
	await _test_navigation_integration()

	print("PHASE1_MIGRATION_TESTS status=%s checks=%d failures=%d" % ["PASS" if failures == 0 else "FAIL", checks, failures])
	quit(0 if failures == 0 else 1)


func _make_temp_dir(tag: String) -> String:
	var dir_path: String = "user://phase1_migration_%s_%d_%d" % [tag, OS.get_process_id(), Time.get_ticks_usec()]
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir_path))
	return dir_path


func _write_bytes(path: String, bytes: PackedByteArray) -> void:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(bytes)
	file.flush()
	file.close()


func _write_signed_envelope(path: String, payload: Dictionary) -> void:
	var parsed: Variant = JSON.parse_string(JSON.stringify(payload, "", true))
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


func _make_synthetic_catalog(ids: Array, entry_id: String = "") -> SyntheticCatalogWithMeta:
	var meta: SyntheticCatalogWithMeta = SyntheticCatalogWithMeta.new()
	meta.entry_level_id = entry_id if not entry_id.is_empty() else String(ids[0])
	for item: Variant in ids:
		meta.available_level_ids.append(String(item))
	return meta


func _test_real_v1_fixture_migration_and_byte_preservation(catalog: LevelCatalog) -> void:
	var fixture_before: PackedByteArray = FileAccess.get_file_as_bytes(FIXTURE_PATH)
	check(not fixture_before.is_empty(), "real g4 schema1 fixture readable")

	var dir: String = _make_temp_dir("real_v1")
	var v1_slot: String = dir.path_join("save_a.json")
	_write_bytes(v1_slot, fixture_before)

	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	var res: Dictionary = repo.load_latest(catalog)
	check(res.ok and res.status == "OK", "real v1 fixture loads ok")
	check(res.get("migrated", false) and not res.get("migration_failed", true), "v1 upgraded cleanly on first load")
	check(int(res.get("schema_version", 0)) == 2 and int(res.get("sequence", 0)) == 2, "upgraded to schema 2 with next sequence")
	check(res.completed.has("level_001") and int(res.completed.level_001.best_moves) == 3, "completed record preserved")
	check(res.prior_unlocked_ids == _typed_ids(["level_001", "level_002"]), "prior unlocked rights computed from catalog")
	check(res.intended_level_id == "level_001", "intended level id preserved from v1 active")
	check(res.active is Dictionary and res.active.is_empty(), "no runtime board restored from disk")

	var v1_after: PackedByteArray = FileAccess.get_file_as_bytes(v1_slot)
	check(v1_after == fixture_before, "v1 slot bytes preserved exactly after migration")

	var v2_slot: String = dir.path_join("save_b.json")
	check(FileAccess.file_exists(v2_slot), "v2 written to separate slot")
	var v2_text: String = FileAccess.get_file_as_string(v2_slot)
	var v2_json: Variant = JSON.parse_string(v2_text)
	check(v2_json is Dictionary and v2_json.has("payload"), "v2 envelope valid JSON")
	var v2_payload: Dictionary = v2_json.payload
	check(int(v2_payload.get("save_schema_version", 0)) == 2 and int(v2_payload.get("sequence", 0)) == 2, "v2 payload header matches")
	for forbidden: String in ["active", "tubes", "move_count", "undo", "history", "circuit_open"]:
		check(not v2_payload.has(forbidden), "v2 payload omits forbidden runtime key: " + forbidden)

	var fixture_after: PackedByteArray = FileAccess.get_file_as_bytes(FIXTURE_PATH)
	check(fixture_after == fixture_before, "source fixture file bytes completely untouched")


func _test_three_copy_rotation_preserves_newest_v1(catalog: LevelCatalog) -> void:
	var dir: String = _make_temp_dir("rotation")
	for index: int in range(3):
		var slot_name: String = "save_%s.json" % SaveRepository.SLOTS[index]
		_write_signed_envelope(dir.path_join(slot_name), {
			"save_schema_version": 1,
			"sequence": index + 1,
			"completed": {"level_001": {"stars": 1, "best_moves": 4}},
			"active": {"level_id": "level_002", "content_version": 1, "move_count": 2, "tubes": [[0], [1], [], []]},
		})
	var newest_v1_before: PackedByteArray = FileAccess.get_file_as_bytes(dir.path_join("save_c.json"))
	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	var res: Dictionary = repo.load_latest(catalog)
	check(res.ok and res.migrated and int(res.sequence) == 4 and int(res.schema_version) == 2, "three-slot v1 upgrades to seq 4")
	check(FileAccess.get_file_as_bytes(dir.path_join("save_c.json")) == newest_v1_before, "newest v1 slot preserved during 3-copy rotation")
	check(res.intended_level_id == "level_002" and res.active.is_empty(), "rotation preserves intended level without runtime board")


func _test_future_valid_and_old_blocked(catalog: LevelCatalog) -> void:
	var dir: String = _make_temp_dir("future_block")
	var fixture_bytes: PackedByteArray = FileAccess.get_file_as_bytes(FIXTURE_PATH)
	_write_bytes(dir.path_join("save_a.json"), fixture_bytes)
	_write_signed_envelope(dir.path_join("save_b.json"), {
		"save_schema_version": 3,
		"sequence": 9,
		"completed": {},
		"prior_unlocked_ids": ["level_001"],
		"intended_level_id": "level_001",
	})

	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	var res: Dictionary = repo.load_latest(catalog)
	check(not res.ok and res.status == "UNSUPPORTED_VERSION" and res.get("write_blocked", false), "future schema blocks load and downgrade")
	check(FileAccess.get_file_as_bytes(dir.path_join("save_a.json")) == fixture_bytes, "future block preserves existing v1 bytes")
	check(not FileAccess.file_exists(dir.path_join("save_c.json")), "future block prevents migration write")
	var write_attempt: Dictionary = repo.write_result(10, {"level_001": {"stars": 1, "best_moves": 3}}, {}, catalog)
	check(not write_attempt.ok and write_attempt.status == "UNSUPPORTED_VERSION", "write_result blocked when future version present")

	var future_algo_file: FileAccess = FileAccess.open(dir.path_join("save_b.json"), FileAccess.WRITE)
	future_algo_file.store_string('{"payload":{"save_schema_version":3},"checksum":"future-algorithm"}')
	future_algo_file.close()
	var algo_res: Dictionary = repo.load_latest(catalog)
	check(not algo_res.ok and algo_res.status == "UNSUPPORTED_VERSION", "future checksum algorithm still blocks")


func _test_migration_failure_retry_and_idempotence(catalog: LevelCatalog) -> void:
	var fixture_bytes: PackedByteArray = FileAccess.get_file_as_bytes(FIXTURE_PATH)
	var dir: String = _make_temp_dir("fail_retry")
	var v1_slot: String = dir.path_join("save_a.json")
	_write_bytes(v1_slot, fixture_bytes)

	var failing_write: FailingWriteSaveRepository = FailingWriteSaveRepository.new()
	failing_write.directory = dir
	var write_fail_res: Dictionary = failing_write.load_latest(catalog)
	check(write_fail_res.ok and write_fail_res.get("migration_failed", false), "write failure reports migration failure without zeroing progress")
	check(write_fail_res.get("migration_status", "") == "WRITE_FAILED", "exact WRITE_FAILED status reported")
	check(write_fail_res.completed.has("level_001") and int(write_fail_res.sequence) == 1, "v1 progress and sequence retained on write failure")
	check(FileAccess.get_file_as_bytes(v1_slot) == fixture_bytes, "v1 bytes preserved on write failure")
	check(not FileAccess.file_exists(dir.path_join("save_b.json")), "no v2 file created on write failure")

	var failing_replace: FailingReplaceSaveRepository = FailingReplaceSaveRepository.new()
	failing_replace.directory = dir
	var replace_fail_res: Dictionary = failing_replace.load_latest(catalog)
	check(replace_fail_res.ok and replace_fail_res.get("migration_failed", false), "replace failure reports migration failure without zeroing progress")
	check(replace_fail_res.get("migration_status", "") == "REPLACE_FAILED", "exact REPLACE_FAILED status reported")
	check(FileAccess.get_file_as_bytes(v1_slot) == fixture_bytes, "v1 bytes preserved on replace failure")
	check(not FileAccess.file_exists(dir.path_join("save_b.json.tmp")), "failed temp file cleaned up")

	var repo: SaveRepository = SaveRepository.new()
	repo.directory = dir
	var retry_res: Dictionary = repo.load_latest(catalog)
	check(retry_res.ok and retry_res.get("migrated", false) and not retry_res.get("migration_failed", true), "retry succeeds after transient failure")
	check(int(retry_res.sequence) == 2 and int(retry_res.schema_version) == 2, "retry writes v2 with sequence 2")
	check(FileAccess.get_file_as_bytes(v1_slot) == fixture_bytes, "v1 bytes still preserved after successful retry")

	var v2_bytes_before: PackedByteArray = FileAccess.get_file_as_bytes(dir.path_join("save_b.json"))
	var idem_res: Dictionary = repo.load_latest(catalog)
	check(idem_res.ok and not idem_res.get("migrated", true) and int(idem_res.sequence) == 2, "subsequent load is idempotent")
	check(not FileAccess.file_exists(dir.path_join("save_c.json")), "idempotent load does not consume extra slot")
	check(FileAccess.get_file_as_bytes(dir.path_join("save_b.json")) == v2_bytes_before, "v2 bytes unchanged on idempotent reload")
	check(FileAccess.get_file_as_bytes(v1_slot) == fixture_bytes, "v1 bytes unchanged on idempotent reload")


func _test_durable_unlock_rights_and_no_runtime_board_restore(catalog: LevelCatalog) -> void:
	var meta: SyntheticCatalogWithMeta = _make_synthetic_catalog(["level_001", "level_002_v2", "level_003", "level_004"])
	meta.retired_level_ids = ["level_000_old"]
	meta.level_replacements = {"level_002": "level_002_v2"}
	meta.prior_unlocks = {"level_003": ["level_000_old"]}

	var meta_dir: String = _make_temp_dir("meta_rights")
	_write_signed_envelope(meta_dir.path_join("save_a.json"), {
		"save_schema_version": 1,
		"sequence": 1,
		"completed": {
			"level_000_old": {"stars": 1, "best_moves": 7},
			"level_002": {"stars": 1, "best_moves": 5},
		},
		"active": {
			"level_id": "level_002",
			"content_version": 1,
			"move_count": 4,
			"tubes": [[0, 1], [1, 0], [], []],
		},
	})
	var meta_repo: SaveRepository = SaveRepository.new()
	meta_repo.directory = meta_dir
	var migrated_meta: Dictionary = meta_repo.load_latest(meta)
	check(migrated_meta.ok and migrated_meta.migrated, "metadata-backed v1 migrates cleanly")
	check(migrated_meta.completed.has("level_000_old") and migrated_meta.completed.has("level_002_v2"), "retired win and replacement credit retained")
	check(migrated_meta.prior_unlocked_ids == _typed_ids(["level_001", "level_002_v2", "level_003"]), "trusted prior unlock rights honored without unlocking level_004")
	check(migrated_meta.intended_level_id == "level_002_v2", "replaced intended level resolved to replacement")
	check(migrated_meta.active.is_empty(), "old runtime board not restored")

	var forged_dir: String = _make_temp_dir("forged")
	_write_signed_envelope(forged_dir.path_join("save_a.json"), {
		"save_schema_version": 2,
		"sequence": 1,
		"completed": {"level_001": {"stars": 1, "best_moves": 3}},
		"prior_unlocked_ids": ["level_001", "level_002", "level_020"],
		"intended_level_id": "level_002",
	})
	var forged_repo: SaveRepository = SaveRepository.new()
	forged_repo.directory = forged_dir
	var forged_res: Dictionary = forged_repo.load_latest(catalog)
	check(not forged_res.ok and forged_res.status == "CORRUPT", "unearned prior_unlocked_ids rejected by trusted authority")

	var runtime_key_dir: String = _make_temp_dir("runtime_key")
	_write_signed_envelope(runtime_key_dir.path_join("save_a.json"), {
		"save_schema_version": 2,
		"sequence": 1,
		"completed": {"level_001": {"stars": 1, "best_moves": 3}},
		"prior_unlocked_ids": ["level_001", "level_002"],
		"intended_level_id": "level_002",
		"tubes": [[0, 1], []],
	})
	var runtime_repo: SaveRepository = SaveRepository.new()
	runtime_repo.directory = runtime_key_dir
	check(not runtime_repo.load_latest(catalog).ok, "schema 2 payload with runtime key rejected")

	var locked_intended_dir: String = _make_temp_dir("locked_intended")
	_write_signed_envelope(locked_intended_dir.path_join("save_a.json"), {
		"save_schema_version": 2,
		"sequence": 1,
		"completed": {"level_001": {"stars": 1, "best_moves": 3}},
		"prior_unlocked_ids": ["level_001", "level_002"],
		"intended_level_id": "level_020",
	})
	var locked_repo: SaveRepository = SaveRepository.new()
	locked_repo.directory = locked_intended_dir
	var locked_res: Dictionary = locked_repo.load_latest(catalog)
	check(locked_res.ok and locked_res.intended_level_id == "", "locked intended level safely falls back to empty")

	var write_dir: String = _make_temp_dir("write_compat")
	var write_repo: SaveRepository = SaveRepository.new()
	write_repo.directory = write_dir
	check(not write_repo.write_result(1, {"level_001": {"stars": 1, "best_moves": 3}}, {"intended_level_id": "level_020"}, catalog).ok, "refuses saving locked intended level")
	var compat_write: Dictionary = write_repo.write_result(1, {"level_001": {"stars": 1, "best_moves": 3}}, {
		"level_id": "level_002",
		"content_version": 1,
		"move_count": 5,
		"tubes": [[0, 1], [1, 0], [], []],
	}, catalog)
	check(compat_write.ok and compat_write.verified.intended_level_id == "level_002" and compat_write.verified.active.is_empty(), "write API strips runtime board and keeps intended_level_id")


func _test_navigation_integration() -> void:
	if not ResourceLoader.exists("res://scenes/navigation/root.tscn"):
		check(true, "headless scene integration skipped when root scene absent")
		return
	var scene: PackedScene = load("res://scenes/navigation/root.tscn") as PackedScene
	if scene == null:
		check(true, "headless scene integration skipped when scene import absent")
		return

	var dir: String = _make_temp_dir("nav")
	var saves: FailingWriteSaveRepository = FailingWriteSaveRepository.new()
	saves.fail_writes = false
	saves.directory = dir

	var nav: NavigationCoordinator = scene.instantiate() as NavigationCoordinator
	nav.set("_saves", saves)
	root.add_child(nav)
	await create_timer(0.65).timeout

	var home: HomeScreen = nav.current_screen() as HomeScreen
	check(home != null and not home.continue_enabled, "fresh home has no in-process continue")
	check(nav.open_level("level_001"), "opens level_001")
	var game: ClassicGame = nav.current_screen() as ClassicGame
	game.reduce_motion = true
	game._on_tube_pressed(0)
	game._on_tube_pressed(3)
	await create_timer(0.14).timeout
	check(game.has_unsaved_move(), "in-process move committed")

	nav.go_home()
	home = nav.current_screen() as HomeScreen
	check(home.continue_enabled and nav._home_target().mode == "resume", "in-process home allows resume")
	nav.continue_game()
	game = nav.current_screen() as ClassicGame
	check(game.has_unsaved_move(), "in-process resume restores board")
	nav.queue_free()
	await process_frame

	var cold: NavigationCoordinator = scene.instantiate() as NavigationCoordinator
	var cold_saves: FailingWriteSaveRepository = FailingWriteSaveRepository.new()
	cold_saves.fail_writes = false
	cold_saves.directory = dir
	cold.set("_saves", cold_saves)
	root.add_child(cold)
	await create_timer(0.65).timeout
	var cold_home: HomeScreen = cold.current_screen() as HomeScreen
	check(not cold_home.continue_enabled, "cold start disables board resume")
	var target: Dictionary = cold._home_target()
	check(target.mode == "play" and target.id == "level_001", "cold start targets intended level for fresh play")
	(cold_home.find_child("PlayButton", true, false) as Button).pressed.emit()
	var fresh_game: ClassicGame = cold.current_screen() as ClassicGame
	fresh_game.reduce_motion = true
	check(not fresh_game.has_unsaved_move() and fresh_game._session.history_size() == 0, "cold start clears moves and undo history")

	for index: int in range(LEVEL1_SOLUTION.size()):
		var move: Vector2i = LEVEL1_SOLUTION[index]
		if index == LEVEL1_SOLUTION.size() - 1:
			cold_saves.fail_writes = true
		fresh_game._on_tube_pressed(move.x)
		fresh_game._on_tube_pressed(move.y)
		await create_timer(0.14).timeout

	check(bool(cold.get("_save_failed")) and not bool(cold.get("_win_persisted")), "win write failure recorded accurately")
	check(String(cold.get("_save_status")) == "WRITE_FAILED", "failure status not mislabeled saved")
	var save_dialog: ConfirmationDialog = cold.get("_save_dialog") as ConfirmationDialog
	check(save_dialog != null and save_dialog.visible, "save warning dialog shown on win save failure")
	save_dialog.hide()
	save_dialog.canceled.emit()
	await process_frame

	var win_dialog: WinDialog = cold.get("_win_dialog") as WinDialog
	check(win_dialog != null and win_dialog.visible and win_dialog._warning.visible, "win dialog surfaces save failure warning")
	cold.go_back()
	check(cold.current_route() == NavigationState.Route.GAME and not bool(cold.get("_win_action_taken")), "Back from win dialog blocked until win persisted")
	cold._on_win_primary()
	check(cold.current_route() == NavigationState.Route.GAME and not bool(cold.get("_win_action_taken")), "Next blocked until win persisted")
	cold._on_win_map()
	check(cold.current_route() == NavigationState.Route.GAME, "Map blocked until win persisted")
	cold._on_win_replay()
	check(cold.current_route() == NavigationState.Route.GAME, "Replay blocked until win persisted")

	save_dialog = cold.get("_save_dialog") as ConfirmationDialog
	cold_saves.fail_writes = false
	save_dialog.hide()
	save_dialog.confirmed.emit()
	await process_frame
	check(not bool(cold.get("_save_failed")) and bool(cold.get("_win_persisted")), "retry save persists completed win")
	check(String(cold.get("_save_status")) == "", "save status cleared only after real persistence")
	cold._on_win_primary()
	check(cold.current_route() == NavigationState.Route.GAME and (cold.current_screen() as ClassicGame).committed_snapshot().level_id == "level_002", "Next transitions cleanly after win persisted")
	cold.queue_free()
	await process_frame

	var retired_catalog: SyntheticCatalogWithMeta = _make_synthetic_catalog(["level_001", "level_002"])
	retired_catalog.retired_level_ids = ["level_000_old"]
	var retired_dir: String = _make_temp_dir("retired_campaign")
	_write_signed_envelope(retired_dir.path_join("save_a.json"), {
		"save_schema_version": 2,
		"sequence": 1,
		"completed": {
			"level_000_old": {"stars": 1, "best_moves": 2},
			"level_001": {"stars": 1, "best_moves": 3},
		},
		"prior_unlocked_ids": ["level_001", "level_002"],
		"intended_level_id": "",
	})
	var retired_saves: SaveRepository = SaveRepository.new()
	retired_saves.directory = retired_dir
	var retired_nav: NavigationCoordinator = scene.instantiate() as NavigationCoordinator
	retired_nav.set("_catalog", retired_catalog)
	retired_nav.set("_saves", retired_saves)
	root.add_child(retired_nav)
	await create_timer(0.65).timeout
	var retired_home: HomeScreen = retired_nav.current_screen() as HomeScreen
	check(retired_home != null and not retired_home.campaign_complete, "campaign_complete uses Progression.is_campaign_complete and ignores retired count")
	retired_nav.queue_free()
	await process_frame


func check(value: bool, test_name: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error("PHASE1_MIGRATION_FAIL " + test_name)
