extends SceneTree

class SyntheticCatalogWithMeta extends LevelCatalog:
	var retired_level_ids: Array[String] = []
	var level_replacements: Dictionary = {}
	var prior_unlocks: Dictionary = {}

var checks: int = 0
var failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_baseline_best_moves_and_no_double_grant()
	_test_reorder()
	_test_retire()
	_test_insert()
	_test_replace()
	_test_prior_unlocks()
	_test_unknown_duplicate_and_malformed()
	_test_catalog_metadata_compatibility()
	print("PHASE1_PROGRESSION_TESTS status=%s checks=%d failures=%d" % ["PASS" if failures == 0 else "FAIL", checks, failures])
	quit(0 if failures == 0 else 1)


func _make_catalog(ids: Array, entry_id: String = "") -> LevelCatalog:
	var resolved_entry: String = entry_id if not entry_id.is_empty() else String(ids[0])
	var result: Dictionary = LevelCatalog.from_data({
		"schema_version": 1,
		"entry_level_id": resolved_entry,
		"available_level_ids": ids,
	})
	check(result.ok, "synthetic catalog valid")
	return result.catalog


func _test_baseline_best_moves_and_no_double_grant() -> void:
	var catalog: LevelCatalog = _make_catalog(["level_001", "level_002", "level_003"])
	var progress: Progression = Progression.new(catalog)
	check(progress.is_unlocked("level_001"), "entry unlocked")
	check(not progress.is_unlocked("level_002") and not progress.is_unlocked("level_003"), "unearned locked")
	check(not progress.record_win("level_002", 2), "locked win refused")
	check(not progress.record_win("level_001", 0), "zero moves refused")
	check(not progress.record_win("level_001", -3), "negative moves refused")
	check(progress.record_win("level_001", 4), "first win recorded")
	check(progress.best_moves_for("level_001") == 4, "best moves stored")
	check(progress.completed_count() == 1 and not progress.is_campaign_complete(), "partial count")
	check(progress.is_unlocked("level_002") and not progress.is_unlocked("level_003"), "only next unlocked")
	check(not progress.record_win("level_001", 1), "no double grant on replay")
	check(progress.best_moves_for("level_001") == 4 and progress.completed_count() == 1, "original best retained on double grant")


func _test_reorder() -> void:
	var reordered: LevelCatalog = _make_catalog(["level_002", "level_001", "level_003"], "level_002")
	var progress: Progression = Progression.new(reordered)
	var save_two: Dictionary = {
		"level_001": {"stars": 1, "best_moves": 3},
		"level_002": {"stars": 1, "best_moves": 5},
	}
	check(progress.load_records(save_two), "reordered save accepted")
	check(progress.best_moves_for("level_001") == 3 and progress.best_moves_for("level_002") == 5, "reordered best moves kept")
	check(progress.completed_count() == 2 and not progress.is_campaign_complete(), "reordered completion count")
	check(progress.is_unlocked("level_001") and progress.is_unlocked("level_002") and progress.is_unlocked("level_003"), "reordered unlocks preserved")

	var moved_after_new: LevelCatalog = _make_catalog(["level_003", "level_004", "level_002", "level_001"], "level_003")
	var gap_progress: Progression = Progression.new(moved_after_new)
	check(gap_progress.load_records({"level_002": {"stars": 1, "best_moves": 6}}), "non-prefix completed ID loaded without predecessor")
	check(gap_progress.is_unlocked("level_003"), "new entry unlocked")
	check(gap_progress.is_unlocked("level_002"), "already completed remains unlocked")
	check(not gap_progress.is_unlocked("level_004"), "unearned level stays locked")
	check(gap_progress.is_unlocked("level_001"), "successor of completed unlocked")


func _test_retire() -> void:
	var catalog: LevelCatalog = _make_catalog(["level_001", "level_003"])
	var save_with_retired: Dictionary = {
		"level_001": {"stars": 1, "best_moves": 3},
		"level_002": {"stars": 1, "best_moves": 5},
	}
	var untrusted: Progression = Progression.new(catalog)
	check(not untrusted.load_records(save_with_retired), "retired ID rejected without trusted metadata")

	var progress: Progression = Progression.new(catalog, ["level_002", "level_002"])
	check(progress.load_records(save_with_retired), "trusted retired ID accepted")
	check(progress.completed.has("level_002") and progress.best_moves_for("level_002") == 5, "retired win stays intact")
	check(progress.is_retired("level_002") and progress.retired_wins().has("level_002"), "retired win queryable")
	check(progress.completed_count() == 1 and progress.total_count() == 2, "retired win excluded from current count")
	check(not progress.is_campaign_complete(), "retired win does not falsely complete campaign")
	check(not progress.is_unlocked("level_002") and not progress.record_win("level_002", 2), "retired level cannot be played or won")
	check(progress.record_win("level_003", 7), "active final level winnable")
	check(progress.completed_count() == 2 and progress.is_campaign_complete(), "campaign completes on active levels")
	check(progress.completed.has("level_002") and progress.best_moves_for("level_002") == 5, "retired win still intact after active win")


func _test_insert() -> void:
	var catalog: LevelCatalog = _make_catalog(["level_001", "level_001_b", "level_002", "level_002_b", "level_003"])
	var progress: Progression = Progression.new(catalog)
	check(progress.load_records({
		"level_001": {"stars": 1, "best_moves": 3},
		"level_002": {"stars": 1, "best_moves": 4},
	}), "inserted catalog loads prior wins without predecessor requirement")
	check(progress.is_unlocked("level_001") and progress.is_unlocked("level_002"), "prior completed levels remain unlocked")
	check(progress.is_unlocked("level_001_b") and progress.is_unlocked("level_002_b"), "inserted levels after completed unlocked")
	check(not progress.is_unlocked("level_003"), "unearned level after inserted level stays locked")
	check(progress.completed_count() == 2, "inserted catalog completion count")

	var fresh: Progression = Progression.new(catalog)
	check(fresh.is_unlocked("level_001") and not fresh.is_unlocked("level_001_b") and not fresh.is_unlocked("level_002"), "fresh player stays locked on inserted catalog")


func _test_replace() -> void:
	var catalog: LevelCatalog = _make_catalog(["level_001", "level_002_v2", "level_003"])
	var old_save: Dictionary = {
		"level_001": {"stars": 1, "best_moves": 3},
		"level_002": {"stars": 1, "best_moves": 6},
	}
	var untrusted: Progression = Progression.new(catalog)
	check(not untrusted.load_records(old_save), "untrusted replacement rejected")

	var progress: Progression = Progression.new(catalog, [], {"level_002": "level_002_v2"})
	check(progress.load_records(old_save), "trusted replacement accepted")
	check(progress.completed.has("level_002_v2") and progress.retired_wins().has("level_002"), "replacement grants current credit and retains the historical ID")
	check(progress.retired_wins()["level_002"].best_moves == 6, "historical best remains under retired ID")
	var replayed: Dictionary = progress.completed.duplicate(true)
	check(progress.load_records(replayed) and progress.completed == replayed, "replacement history reload is idempotent")
	check(progress.best_moves_for("level_002_v2") == 6 and progress.completed_count() == 2, "replacement preserves historical best")
	check(progress.replacement_for("level_002") == "level_002_v2", "replacement lookup exposed")
	check(progress.is_unlocked("level_003") and not progress.is_unlocked("level_002"), "replacement unlocks successor only")
	check(not progress.record_win("level_002_v2", 2), "no double grant on replacement level")
	check(not progress.record_win("level_002", 2), "no grant on old replaced ID")
	check(progress.best_moves_for("level_002_v2") == 6, "replacement best moves unchanged after duplicate attempt")

	var merge_a: Progression = Progression.new(catalog, [], {"level_002": "level_002_v2"})
	check(merge_a.load_records({
		"level_002": {"stars": 1, "best_moves": 4},
		"level_002_v2": {"stars": 1, "best_moves": 7},
	}), "old and new both present merges cleanly")
	check(merge_a.best_moves_for("level_002_v2") == 4 and merge_a.completed_count() == 1, "min best moves preserved when old better")

	var merge_b: Progression = Progression.new(catalog, [], {"level_002": "level_002_v2"})
	check(merge_b.load_records({
		"level_002_v2": {"stars": 1, "best_moves": 5},
		"level_002": {"stars": 1, "best_moves": 8},
	}), "new and old both present merges cleanly")
	check(merge_b.best_moves_for("level_002_v2") == 5 and merge_b.completed_count() == 1, "min best moves preserved when new better")

	var multi_replace: Progression = Progression.new(catalog, [], {
		"level_002_a": "level_002_v2",
		"level_002_b": "level_002_v2",
		"level_001": "level_002_v2",
		"level_bad": "level_404",
		"level_self": "level_self",
	})
	check(multi_replace.replacement_for("level_001") == "", "active ID cannot be replaced")
	check(multi_replace.replacement_for("level_bad") == "", "unknown replacement target ignored")
	check(multi_replace.replacement_for("level_self") == "", "self replacement ignored")
	check(multi_replace.load_records({
		"level_002_a": {"stars": 1, "best_moves": 9},
		"level_002_b": {"stars": 1, "best_moves": 3},
	}), "multiple old replacements merge")
	check(multi_replace.best_moves_for("level_002_v2") == 3, "best moves across multiple replacements")


func _test_prior_unlocks() -> void:
	var inserted: LevelCatalog = _make_catalog(["level_001", "level_001_b", "level_002", "level_003"])
	var priors: Dictionary = {"level_002": ["level_001"], "level_003": ["level_404", "level_003"]}

	var fresh: Progression = Progression.new(inserted, [], {}, priors)
	check(fresh.is_unlocked("level_001"), "fresh entry unlocked")
	check(not fresh.is_unlocked("level_002") and not fresh.is_unlocked("level_003"), "unearned prior unlock target stays locked for fresh save")

	var earned: Progression = Progression.new(inserted, [], {}, priors)
	check(earned.load_records({"level_001": {"stars": 1, "best_moves": 3}}), "earned save loads")
	check(earned.is_unlocked("level_001_b") and earned.is_unlocked("level_002"), "prior unlock right unlocks previously earned target")
	check(not earned.is_unlocked("level_003"), "unknown/self prior prereq does not unlock unearned level")

	var retired_prereq_catalog: LevelCatalog = _make_catalog(["level_000_new", "level_002", "level_003"])
	var with_retired_prereq: Progression = Progression.new(
		retired_prereq_catalog,
		["level_001"],
		{},
		{"level_002": ["level_001"]}
	)
	check(with_retired_prereq.load_records({"level_001": {"stars": 1, "best_moves": 4}}), "retired prereq loads")
	check(with_retired_prereq.is_unlocked("level_002") and not with_retired_prereq.is_unlocked("level_003"), "retired prereq grants prior unlock only to target")

	var replaced_prereq_catalog: LevelCatalog = _make_catalog(["level_001_v2", "level_001_b", "level_002"])
	var with_replaced_prereq: Progression = Progression.new(
		replaced_prereq_catalog,
		[],
		{"level_001": "level_001_v2"},
		{"level_002": "level_001"}
	)
	check(with_replaced_prereq.load_records({"level_001": {"stars": 1, "best_moves": 4}}), "replaced prereq loads")
	check(with_replaced_prereq.is_unlocked("level_002"), "replaced prereq satisfies prior unlock")


func _test_unknown_duplicate_and_malformed() -> void:
	var dup_catalog: Dictionary = LevelCatalog.from_data({
		"schema_version": 1,
		"entry_level_id": "level_001",
		"available_level_ids": ["level_001", "level_001"],
	})
	check(not dup_catalog.ok, "duplicate ID in catalog rejected")

	var catalog: LevelCatalog = _make_catalog(["level_001", "level_002"])
	var progress: Progression = Progression.new(catalog)
	check(progress.record_win("level_001", 3), "seed valid record")

	var bad_inputs: Array = [
		null,
		[],
		"level_001",
		42,
		{"level_404": {"stars": 1, "best_moves": 2}},
		{123: {"stars": 1, "best_moves": 2}},
		{"": {"stars": 1, "best_moves": 2}},
		{"stage_001": {"stars": 1, "best_moves": 2}},
		{"../level_001": {"stars": 1, "best_moves": 2}},
		{"level_001;bad": {"stars": 1, "best_moves": 2}},
		{"level_" + "a".repeat(60): {"stars": 1, "best_moves": 2}},
		{"level_001": "not_a_dict"},
		{"level_001": {"stars": 1}},
		{"level_001": {"best_moves": 2}},
		{"level_001": {"stars": 1, "best_moves": 2, "extra": 1}},
		{"level_001": {"stars": 0, "best_moves": 2}},
		{"level_001": {"stars": 2, "best_moves": 2}},
		{"level_001": {"stars": -1, "best_moves": 2}},
		{"level_001": {"stars": 1.5, "best_moves": 2}},
		{"level_001": {"stars": "1", "best_moves": 2}},
		{"level_001": {"stars": true, "best_moves": 2}},
		{"level_001": {"stars": 1, "best_moves": 0}},
		{"level_001": {"stars": 1, "best_moves": -2}},
		{"level_001": {"stars": 1, "best_moves": 2.5}},
		{"level_001": {"stars": 1, "best_moves": "3"}},
		{"level_001": {"stars": 1, "best_moves": false}},
		{"level_001": {"stars": 1, "best_moves": INF}},
		{"level_001": {"stars": 1, "best_moves": NAN}},
		{"level_001": {"stars": 1, "best_moves": 1}, "level_404": {"stars": 1, "best_moves": 1}},
	]
	for bad: Variant in bad_inputs:
		check(not progress.load_records(bad), "malformed or unknown rejected")
	check(progress.best_moves_for("level_001") == 3 and progress.completed_count() == 1, "failed loads do not mutate state")

	check(progress.load_records({"level_001": {"stars": 1.0, "best_moves": 5.0}}), "JSON float integers accepted")
	check(progress.best_moves_for("level_001") == 5 and typeof(progress.completed["level_001"]["best_moves"]) == TYPE_INT, "JSON floats normalized to int")


func _test_catalog_metadata_compatibility() -> void:
	var meta_catalog: SyntheticCatalogWithMeta = SyntheticCatalogWithMeta.new()
	meta_catalog.entry_level_id = "level_001"
	meta_catalog.available_level_ids = ["level_001", "level_002_v2", "level_003", "level_004"]
	meta_catalog.retired_level_ids = ["level_000_old"]
	meta_catalog.level_replacements = {"level_002": "level_002_v2"}
	meta_catalog.prior_unlocks = {"level_003": ["level_000_old"]}

	var progress: Progression = Progression.new(meta_catalog)
	check(progress.load_records({
		"level_000_old": {"stars": 1, "best_moves": 9},
		"level_002": {"stars": 1, "best_moves": 4},
	}), "catalog metadata loaded via single-arg constructor")
	check(progress.completed.has("level_000_old") and progress.retired_wins().has("level_000_old"), "catalog metadata retired win intact")
	check(progress.best_moves_for("level_002_v2") == 4 and progress.completed_count() == 1, "catalog metadata replacement migrated and counted accurately")
	check(progress.is_unlocked("level_003") and not progress.is_unlocked("level_004"), "catalog metadata prior unlock honored without unlocking unearned levels")
	check(not progress.record_win("level_002_v2", 1), "catalog metadata replacement avoids double grant")


func check(value: bool, test_name: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error("PHASE1_PROGRESSION_FAIL " + test_name)
