extends SceneTree

const PuzzleSolver = preload("res://scripts/domain/puzzle_solver.gd")
const PuzzleMetrics = preload("res://scripts/domain/puzzle_metrics.gd")

var checks: int = 0
var failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _check(value: bool, label: String, diag: String = "") -> void:
	checks += 1
	if not value:
		failures += 1
		if diag.is_empty():
			push_error("PHASE2_METRICS_FAIL " + label)
		else:
			push_error("PHASE2_METRICS_FAIL %s | %s" % [label, diag])


func _fmt_diag(metrics: Dictionary) -> String:
	return "status=%s reason=%s min=%s vis=%s exp=%s root=%s search=%s time=%s%s bytes=%s" % [
		str(metrics.get("status", "")),
		str(metrics.get("reason", "")),
		str(metrics.get("minimum_moves", "<omitted>")),
		str(metrics.get("visited_states", "")),
		str(metrics.get("expanded_states", "")),
		str(metrics.get("root_legal_moves", "")),
		str(metrics.get("search_legal_moves", "")),
		str(metrics.get("search_time_ms", "")),
		str(metrics.get("search_time_unit", "")),
		str(metrics.get("estimated_bytes", "")),
	]


func _make_state(
	tube_layers: Array,
	capacity: int = 4,
	circuit: Dictionary = {},
	circuit_open: bool = false,
	move_count: int = 0
) -> GameState:
	var state: GameState = GameState.new()
	state.level_id = "metrics_test"
	state.content_version = 1
	state.capacity = capacity
	state.move_count = move_count
	state.circuit = circuit.duplicate(true)
	state.circuit_open = circuit_open
	for raw_layers: Variant in tube_layers:
		var typed_layers: Array[int] = []
		for colour: Variant in (raw_layers as Array):
			typed_layers.append(int(colour))
		state.tubes.append(TubeModel.new(typed_layers))
	return state


func _expected_root_legal_moves(state: GameState) -> int:
	var count: int = 0
	var tube_count: int = state.tubes.size()
	for source: int in range(tube_count):
		for destination: int in range(tube_count):
			if source != destination and MoveRules.validate(state, source, destination).is_empty():
				count += 1
	return count


func _check_common_shape(
	metrics: Dictionary,
	expected_max_states: int,
	expected_timeout_ms: int,
	expected_max_memory_bytes: int,
	label: String
) -> void:
	var diag: String = _fmt_diag(metrics)
	for required_key: String in [
		"status",
		"reason",
		"visited_states",
		"expanded_states",
		"root_legal_moves",
		"search_legal_moves",
		"mechanics",
		"search_time_ms",
		"search_time_unit",
		"limits",
		"estimated_bytes",
	]:
		_check(metrics.has(required_key), "%s has key %s" % [label, required_key], diag)

	_check(metrics.get("search_time_unit") == "ms", label + " search_time_unit == ms", diag)
	var time_val: Variant = metrics.get("search_time_ms", -1.0)
	_check(
		(typeof(time_val) == TYPE_FLOAT or typeof(time_val) == TYPE_INT)
		and is_finite(float(time_val))
		and float(time_val) >= 0.0,
		label + " search_time_ms finite >= 0",
		diag
	)

	var limits_var: Variant = metrics.get("limits")
	_check(limits_var is Dictionary, label + " limits is Dictionary", diag)
	if limits_var is Dictionary:
		var limits: Dictionary = limits_var as Dictionary
		_check(
			int(limits.get("max_states", -999)) == expected_max_states
			and int(limits.get("timeout_ms", -999)) == expected_timeout_ms
			and int(limits.get("max_memory_bytes", -999)) == expected_max_memory_bytes,
			label + " limits match arguments",
			diag
		)

	_check(int(metrics.get("estimated_bytes", -1)) >= 0, label + " estimated_bytes >= 0", diag)
	_check(metrics.get("mechanics") is Dictionary, label + " mechanics is Dictionary", diag)


func _test_solvable_root_and_bfs() -> void:
	# 1. Already-won Classic board with one empty tube: minimum_moves == 0, root_legal_moves == 2, search_legal_moves == 0.
	var classic_won: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1], []], 4)
	var classic_won_id: String = classic_won.identity()
	var t_before_0: int = Time.get_ticks_usec()
	var won_m: Dictionary = PuzzleMetrics.measure(classic_won)
	var t_after_0: int = Time.get_ticks_usec()
	var won_diag: String = _fmt_diag(won_m)
	_check_common_shape(won_m, PuzzleSolver.DEFAULT_MAX_STATES, PuzzleSolver.DEFAULT_TIMEOUT_MS, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "classic_won")
	_check(won_m.get("status") == "SOLVABLE", "classic_won status SOLVABLE", won_diag)
	_check(won_m.get("reason") == "", "classic_won reason empty", won_diag)
	_check(won_m.has("minimum_moves") and int(won_m.get("minimum_moves", -1)) == 0, "classic_won minimum_moves == 0", won_diag)
	_check(int(won_m.get("visited_states", -1)) == 1, "classic_won visited_states == 1", won_diag)
	_check(int(won_m.get("expanded_states", -1)) == 0, "classic_won expanded_states == 0", won_diag)
	_check(int(won_m.get("root_legal_moves", -1)) == 2, "classic_won root_legal_moves == 2", won_diag)
	_check(int(won_m.get("search_legal_moves", -1)) == 0, "classic_won search_legal_moves == 0", won_diag)
	_check(int(won_m.get("estimated_bytes", -1)) == 0, "classic_won estimated_bytes == 0", won_diag)
	_check(float(won_m.get("search_time_ms", -1.0)) <= float(maxi(0, t_after_0 - t_before_0)) / 1000.0 + 0.001, "classic_won monotonic upper bound", won_diag)
	var won_mech: Dictionary = won_m.get("mechanics", {}) as Dictionary
	_check(won_mech.get("active", ["bad"]) == [], "classic_won mechanics active empty", won_diag)
	_check(classic_won.identity() == classic_won_id, "classic_won caller state untouched", won_diag)

	# 2. Already-won open Circuit board (no empty tube): minimum_moves == 0, root_legal_moves == 0, search_legal_moves == 0.
	var open_circuit_def: Dictionary = {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 0,
	}
	var circuit_won: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1]], 4, open_circuit_def, true)
	var circuit_won_id: String = circuit_won.identity()
	var circuit_won_def_before: Dictionary = circuit_won.circuit.duplicate(true)
	var cw_m: Dictionary = PuzzleMetrics.measure(circuit_won)
	var cw_diag: String = _fmt_diag(cw_m)
	_check_common_shape(cw_m, PuzzleSolver.DEFAULT_MAX_STATES, PuzzleSolver.DEFAULT_TIMEOUT_MS, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "circuit_won")
	_check(cw_m.get("status") == "SOLVABLE", "circuit_won status SOLVABLE", cw_diag)
	_check(cw_m.has("minimum_moves") and int(cw_m.get("minimum_moves", -1)) == 0, "circuit_won minimum_moves == 0", cw_diag)
	_check(int(cw_m.get("root_legal_moves", -1)) == 0, "circuit_won root_legal_moves == 0", cw_diag)
	_check(int(cw_m.get("search_legal_moves", -1)) == 0, "circuit_won search_legal_moves == 0", cw_diag)
	var cw_mech: Dictionary = cw_m.get("mechanics", {}) as Dictionary
	_check(cw_mech.get("active", []) == ["layer_circuit"], "circuit_won mechanics active layer_circuit", cw_diag)
	_check(cw_mech.get("layer_circuit") == open_circuit_def, "circuit_won mechanics layer_circuit matches", cw_diag)
	_check(cw_mech.get("circuit_open") == true, "circuit_won mechanics circuit_open == true", cw_diag)
	_check(circuit_won.identity() == circuit_won_id and circuit_won.circuit == circuit_won_def_before, "circuit_won caller untouched", cw_diag)

	# 3. Classic BFS solvable board: verify root_legal_moves vs search_legal_moves and agreement with PuzzleSolver.
	var classic_bfs: GameState = _make_state([[0, 1, 2, 0], [1, 2, 0, 1], [2, 0, 1, 2], []], 4)
	var classic_bfs_id: String = classic_bfs.identity()
	var solver_res: Dictionary = PuzzleSolver.solve(classic_bfs)
	var bfs_m: Dictionary = PuzzleMetrics.measure(classic_bfs)
	var bfs_diag: String = _fmt_diag(bfs_m)
	_check_common_shape(bfs_m, PuzzleSolver.DEFAULT_MAX_STATES, PuzzleSolver.DEFAULT_TIMEOUT_MS, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "classic_bfs")
	_check(bfs_m.get("status") == "SOLVABLE", "classic_bfs status SOLVABLE", bfs_diag)
	_check(bfs_m.get("reason") == "", "classic_bfs reason empty", bfs_diag)
	_check(int(bfs_m.get("minimum_moves", -1)) == 10, "classic_bfs minimum_moves == 10", bfs_diag)
	_check(int(bfs_m.get("visited_states", -1)) == int(solver_res.get("visited_states", -2)), "classic_bfs visited_states matches solver", bfs_diag)
	_check(int(bfs_m.get("expanded_states", -1)) == int(solver_res.get("expanded_states", -2)), "classic_bfs expanded_states matches solver", bfs_diag)
	_check(int(bfs_m.get("search_legal_moves", -1)) == int(solver_res.get("search_legal_moves", -2)), "classic_bfs search_legal_moves matches solver", bfs_diag)
	_check(int(bfs_m.get("root_legal_moves", -1)) == _expected_root_legal_moves(classic_bfs), "classic_bfs root_legal_moves == 3", bfs_diag)
	_check(int(bfs_m.get("root_legal_moves", -1)) == 3, "classic_bfs exact root_legal_moves == 3", bfs_diag)
	_check(int(bfs_m.get("search_legal_moves", 0)) > int(bfs_m.get("root_legal_moves", 0)), "classic_bfs search_legal_moves > root_legal_moves", bfs_diag)
	_check(int(bfs_m.get("estimated_bytes", 0)) > 0, "classic_bfs estimated_bytes > 0", bfs_diag)
	_check(classic_bfs.identity() == classic_bfs_id, "classic_bfs caller untouched", bfs_diag)

	# 4. Shipped Circuit level 15: verify mechanics snapshot, search_legal_moves, and copy isolation.
	var loaded_15: Dictionary = LevelLoader.read_file("res://content/levels/level_015.json")
	_check(bool(loaded_15.get("ok", false)), "level_015 loads")
	var state_15: GameState = loaded_15.get("state") as GameState
	if state_15 != null:
		var id_15: String = state_15.identity()
		var circ_15: Dictionary = state_15.circuit.duplicate(true)
		var s15_solver: Dictionary = PuzzleSolver.solve(state_15)
		var m15_a: Dictionary = PuzzleMetrics.measure(state_15)
		var m15_b: Dictionary = PuzzleMetrics.measure(state_15)
		var diag_15: String = _fmt_diag(m15_a)
		_check_common_shape(m15_a, PuzzleSolver.DEFAULT_MAX_STATES, PuzzleSolver.DEFAULT_TIMEOUT_MS, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "level_015")
		_check(m15_a.get("status") == "SOLVABLE", "level_015 SOLVABLE", diag_15)
		_check(int(m15_a.get("minimum_moves", -1)) == int(s15_solver.get("minimum_moves", -2)), "level_015 minimum_moves matches solver", diag_15)
		_check(int(m15_a.get("search_legal_moves", -1)) == int(s15_solver.get("search_legal_moves", -2)), "level_015 search_legal_moves matches solver", diag_15)
		_check(int(m15_a.get("root_legal_moves", -1)) == _expected_root_legal_moves(state_15), "level_015 root_legal_moves matches MoveRules.validate", diag_15)
		_check(
			int(m15_a.get("visited_states", -1)) == int(m15_b.get("visited_states", -2))
			and int(m15_a.get("expanded_states", -1)) == int(m15_b.get("expanded_states", -2))
			and int(m15_a.get("search_legal_moves", -1)) == int(m15_b.get("search_legal_moves", -2))
			and int(m15_a.get("root_legal_moves", -1)) == int(m15_b.get("root_legal_moves", -2))
			and int(m15_a.get("estimated_bytes", -1)) == int(m15_b.get("estimated_bytes", -2)),
			"level_015 deterministic counts",
			diag_15
		)
		var mech_15: Dictionary = m15_a.get("mechanics", {}) as Dictionary
		_check(mech_15.get("active", []) == ["layer_circuit"], "level_015 mechanics active layer_circuit", diag_15)
		_check(mech_15.get("layer_circuit") == circ_15, "level_015 mechanics layer_circuit matches", diag_15)
		_check(mech_15.get("circuit_open") == false, "level_015 mechanics circuit_open == false", diag_15)
		# Mutate returned mechanics dictionary and verify caller state.circuit is unaffected.
		(mech_15.get("layer_circuit") as Dictionary)["sensor_tube"] = 999
		_check(state_15.identity() == id_15 and state_15.circuit == circ_15, "level_015 caller snapshot and circuit untouched", diag_15)


func _test_circuit_latch_root_moves() -> void:
	# Tube 0 has [0, 0], Tube 1 (gate) has [1, 1], Tube 2 (sensor) is [], Tube 3 is [].
	# With circuit closed (gate = tube 1), moves from/to tube 1 are blocked by CircuitRules.
	# Legal root moves when closed: 0->2, 0->3 (2 moves).
	# Legal root moves when open: 0->2, 0->3, 1->2, 1->3 (4 moves).
	var circuit_def: Dictionary = {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 2,
		"gate_tube": 1,
		"target_colour": 0,
	}
	var closed_state: GameState = _make_state([[0, 0], [1, 1], [], []], 4, circuit_def, false)
	var open_state: GameState = _make_state([[0, 0], [1, 1], [], []], 4, circuit_def, true)
	var closed_id: String = closed_state.identity()
	var open_id: String = open_state.identity()

	var closed_m: Dictionary = PuzzleMetrics.measure(closed_state)
	var open_m: Dictionary = PuzzleMetrics.measure(open_state)
	_check(int(closed_m.get("root_legal_moves", -1)) == 2, "closed circuit excludes gate moves at root (2)", _fmt_diag(closed_m))
	_check(int(open_m.get("root_legal_moves", -1)) == 4, "open circuit allows gate moves at root (4)", _fmt_diag(open_m))
	_check((closed_m.get("mechanics", {}) as Dictionary).get("circuit_open") == false, "closed circuit mechanics circuit_open == false")
	_check((open_m.get("mechanics", {}) as Dictionary).get("circuit_open") == true, "open circuit mechanics circuit_open == true")
	_check(closed_state.identity() == closed_id, "closed_state untouched")
	_check(open_state.identity() == open_id, "open_state untouched")

	# Opening sensor latch mid-search unlocks gate tube for solution.
	var latch_puzzle: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1], [2, 2, 2, 2], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 2,
	}, false)
	var latch_id: String = latch_puzzle.identity()
	var latch_m: Dictionary = PuzzleMetrics.measure(latch_puzzle)
	var latch_diag: String = _fmt_diag(latch_m)
	_check(latch_m.get("status") == "SOLVABLE", "latch_puzzle SOLVABLE", latch_diag)
	_check(int(latch_m.get("minimum_moves", -1)) == 2, "latch_puzzle minimum_moves == 2", latch_diag)
	_check(int(latch_m.get("root_legal_moves", -1)) == 2, "latch_puzzle closed gate root_legal_moves == 2", latch_diag)
	_check(int(latch_m.get("search_legal_moves", 0)) >= 2, "latch_puzzle search_legal_moves >= 2", latch_diag)
	_check(latch_puzzle.identity() == latch_id, "latch_puzzle untouched", latch_diag)


func _test_unsolvable_and_exact_cap_boundary() -> void:
	# Classic 3-colour unsolvable board has exactly 7 reachable canonical states.
	var unsolv_load: Dictionary = LevelLoader.from_data({
		"schema_version": 1,
		"level_id": "metrics_unsolvable_3c",
		"content_version": 1,
		"capacity": 4,
		"palette": ["coral", "teal", "amber"],
		"tubes_bottom_to_top": [[0, 1, 2, 0], [0, 1, 2, 0], [1, 2, 1, 2], []],
		"mechanics": []
	})
	_check(bool(unsolv_load.get("ok", false)), "unsolv_3c loads")
	var unsolv_state: GameState = unsolv_load.get("state") as GameState
	if unsolv_state != null:
		var unsolv_id: String = unsolv_state.identity()
		var unsolv_solver: Dictionary = PuzzleSolver.solve(unsolv_state)
		var unsolv_m: Dictionary = PuzzleMetrics.measure(unsolv_state)
		var unsolv_diag: String = _fmt_diag(unsolv_m)
		_check_common_shape(unsolv_m, PuzzleSolver.DEFAULT_MAX_STATES, PuzzleSolver.DEFAULT_TIMEOUT_MS, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "unsolv_3c")
		_check(unsolv_m.get("status") == "UNSOLVABLE", "unsolv_3c status UNSOLVABLE", unsolv_diag)
		_check(unsolv_m.get("reason") == "", "unsolv_3c reason empty", unsolv_diag)
		_check(not unsolv_m.has("minimum_moves"), "unsolv_3c omits minimum_moves", unsolv_diag)
		_check(int(unsolv_m.get("visited_states", -1)) == 7, "unsolv_3c visited_states == 7", unsolv_diag)
		_check(int(unsolv_m.get("search_legal_moves", -1)) == int(unsolv_solver.get("search_legal_moves", -2)), "unsolv_3c search_legal_moves matches solver", unsolv_diag)
		_check(int(unsolv_m.get("search_legal_moves", 0)) > 0, "unsolv_3c search_legal_moves > 0", unsolv_diag)
		_check(int(unsolv_m.get("root_legal_moves", -1)) == _expected_root_legal_moves(unsolv_state), "unsolv_3c root_legal_moves matches MoveRules.validate", unsolv_diag)

		# Exact max_states cap boundary: 7 succeeds as UNSOLVABLE, 6 stops at STATE_BUDGET.
		var exact_cap: Dictionary = PuzzleMetrics.measure(unsolv_state, 7, 5000)
		var exact_diag: String = _fmt_diag(exact_cap)
		_check_common_shape(exact_cap, 7, 5000, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "exact_cap_7")
		_check(exact_cap.get("status") == "UNSOLVABLE", "exact_cap_7 returns UNSOLVABLE", exact_diag)
		_check(exact_cap.get("reason") == "", "exact_cap_7 reason empty", exact_diag)
		_check(not exact_cap.has("minimum_moves"), "exact_cap_7 omits minimum_moves", exact_diag)
		_check(int(exact_cap.get("visited_states", -1)) == 7, "exact_cap_7 visited_states == 7", exact_diag)

		var below_cap: Dictionary = PuzzleMetrics.measure(unsolv_state, 6, 5000)
		var below_diag: String = _fmt_diag(below_cap)
		_check_common_shape(below_cap, 6, 5000, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "below_cap_6")
		_check(below_cap.get("status") == "UNKNOWN", "below_cap_6 returns UNKNOWN", below_diag)
		_check(below_cap.get("reason") == "STATE_BUDGET", "below_cap_6 reason STATE_BUDGET", below_diag)
		_check(not below_cap.has("minimum_moves"), "below_cap_6 omits minimum_moves", below_diag)
		_check(int(below_cap.get("visited_states", -1)) == 6, "below_cap_6 visited_states == 6", below_diag)
		_check(unsolv_state.identity() == unsolv_id, "unsolv_3c caller untouched", below_diag)

	# Locked unsolvable circuit board.
	var locked_circuit: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1], [], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 1,
	})
	var locked_id: String = locked_circuit.identity()
	var locked_m: Dictionary = PuzzleMetrics.measure(locked_circuit)
	var locked_diag: String = _fmt_diag(locked_m)
	_check(locked_m.get("status") == "UNSOLVABLE", "locked_circuit UNSOLVABLE", locked_diag)
	_check(not locked_m.has("minimum_moves"), "locked_circuit omits minimum_moves", locked_diag)
	_check((locked_m.get("mechanics", {}) as Dictionary).get("active", []) == ["layer_circuit"], "locked_circuit mechanics active", locked_diag)
	_check(locked_circuit.identity() == locked_id, "locked_circuit untouched", locked_diag)


func _test_unknown_budgets() -> void:
	var loaded_15: Dictionary = LevelLoader.read_file("res://content/levels/level_015.json")
	var loaded_19: Dictionary = LevelLoader.read_file("res://content/levels/level_019.json")
	_check(bool(loaded_15.get("ok", false)) and bool(loaded_19.get("ok", false)), "levels 15 and 19 load for UNKNOWN tests")
	var state_15: GameState = loaded_15.get("state") as GameState
	var state_19: GameState = loaded_19.get("state") as GameState
	if state_15 == null or state_19 == null:
		return

	var id_15: String = state_15.identity()
	var id_19: String = state_19.identity()

	# TIMEOUT
	var timeout_m: Dictionary = PuzzleMetrics.measure(state_15, 300000, 0, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES)
	var timeout_diag: String = _fmt_diag(timeout_m)
	_check_common_shape(timeout_m, 300000, 0, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "timeout_0ms")
	_check(timeout_m.get("status") == "UNKNOWN", "timeout_0ms status UNKNOWN", timeout_diag)
	_check(timeout_m.get("reason") == "TIMEOUT", "timeout_0ms reason TIMEOUT", timeout_diag)
	_check(not timeout_m.has("minimum_moves"), "timeout_0ms omits minimum_moves", timeout_diag)
	_check(int(timeout_m.get("visited_states", -1)) == 1, "timeout_0ms visited_states == 1", timeout_diag)
	_check(int(timeout_m.get("expanded_states", -1)) == 0, "timeout_0ms expanded_states == 0", timeout_diag)
	_check(int(timeout_m.get("search_legal_moves", -1)) == 0, "timeout_0ms search_legal_moves == 0", timeout_diag)
	_check(int(timeout_m.get("root_legal_moves", -1)) == _expected_root_legal_moves(state_15), "timeout_0ms root_legal_moves computed", timeout_diag)

	# STATE_BUDGET
	var state_budget_m: Dictionary = PuzzleMetrics.measure(state_19, 1, 5000, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES)
	var sb_diag: String = _fmt_diag(state_budget_m)
	_check_common_shape(state_budget_m, 1, 5000, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "state_budget_1")
	_check(state_budget_m.get("status") == "UNKNOWN", "state_budget_1 status UNKNOWN", sb_diag)
	_check(state_budget_m.get("reason") == "STATE_BUDGET", "state_budget_1 reason STATE_BUDGET", sb_diag)
	_check(not state_budget_m.has("minimum_moves"), "state_budget_1 omits minimum_moves", sb_diag)
	_check(int(state_budget_m.get("visited_states", -1)) == 1, "state_budget_1 visited_states == 1", sb_diag)
	_check(int(state_budget_m.get("expanded_states", -1)) == 1, "state_budget_1 expanded_states == 1", sb_diag)

	# MEMORY_BUDGET (pre-admission = 1 byte)
	var mem_imm_m: Dictionary = PuzzleMetrics.measure(state_19, 300000, 5000, 1)
	var mem_imm_diag: String = _fmt_diag(mem_imm_m)
	_check_common_shape(mem_imm_m, 300000, 5000, 1, "memory_budget_1")
	_check(mem_imm_m.get("status") == "UNKNOWN", "memory_budget_1 status UNKNOWN", mem_imm_diag)
	_check(mem_imm_m.get("reason") == "MEMORY_BUDGET", "memory_budget_1 reason MEMORY_BUDGET", mem_imm_diag)
	_check(not mem_imm_m.has("minimum_moves"), "memory_budget_1 omits minimum_moves", mem_imm_diag)
	_check(int(mem_imm_m.get("visited_states", -1)) == 0, "memory_budget_1 visited_states == 0", mem_imm_diag)
	_check(int(mem_imm_m.get("expanded_states", -1)) == 0, "memory_budget_1 expanded_states == 0", mem_imm_diag)
	_check(int(mem_imm_m.get("estimated_bytes", -1)) == 0, "memory_budget_1 estimated_bytes == 0", mem_imm_diag)

	# MEMORY_BUDGET (mid-search = 2048 bytes)
	var mem_mid_m: Dictionary = PuzzleMetrics.measure(state_19, 300000, 5000, 2048)
	var mem_mid_diag: String = _fmt_diag(mem_mid_m)
	_check_common_shape(mem_mid_m, 300000, 5000, 2048, "memory_budget_2048")
	_check(mem_mid_m.get("status") == "UNKNOWN", "memory_budget_2048 status UNKNOWN", mem_mid_diag)
	_check(mem_mid_m.get("reason") == "MEMORY_BUDGET", "memory_budget_2048 reason MEMORY_BUDGET", mem_mid_diag)
	_check(not mem_mid_m.has("minimum_moves"), "memory_budget_2048 omits minimum_moves", mem_mid_diag)
	_check(int(mem_mid_m.get("expanded_states", 0)) >= 1, "memory_budget_2048 expanded_states >= 1", mem_mid_diag)
	_check(int(mem_mid_m.get("search_legal_moves", 0)) >= 1, "memory_budget_2048 search_legal_moves >= 1", mem_mid_diag)
	_check(int(mem_mid_m.get("estimated_bytes", 0)) > 0 and int(mem_mid_m.get("estimated_bytes", 9999)) <= 2048, "memory_budget_2048 estimated_bytes within bound", mem_mid_diag)

	_check(state_15.identity() == id_15 and state_19.identity() == id_19, "levels 15 and 19 caller states untouched")


func _test_invalid_inputs() -> void:
	var valid: GameState = _make_state([[0, 0, 1, 1], [1, 1, 0, 0], []], 4)
	var valid_id: String = valid.identity()

	var null_m: Dictionary = PuzzleMetrics.measure(null)
	_check_common_shape(null_m, PuzzleSolver.DEFAULT_MAX_STATES, PuzzleSolver.DEFAULT_TIMEOUT_MS, PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES, "null_state")
	_check(null_m.get("status") == "INVALID_INPUT" and null_m.get("reason") == "NULL_STATE", "null_state INVALID_INPUT", _fmt_diag(null_m))
	_check(not null_m.has("minimum_moves"), "null_state omits minimum_moves")
	_check(int(null_m.get("root_legal_moves", -1)) == 0, "null_state root_legal_moves == 0")
	_check(int(null_m.get("search_legal_moves", -1)) == 0, "null_state search_legal_moves == 0")
	_check((null_m.get("mechanics", {}) as Dictionary).get("active", ["bad"]) == [], "null_state mechanics active empty")

	var bad_states_m: Dictionary = PuzzleMetrics.measure(valid, 0, 5000, 1024)
	_check_common_shape(bad_states_m, 0, 5000, 1024, "bad_max_states")
	_check(bad_states_m.get("status") == "INVALID_INPUT" and bad_states_m.get("reason") == "INVALID_STATE_BUDGET", "bad_max_states INVALID_STATE_BUDGET")
	_check(not bad_states_m.has("minimum_moves"), "bad_max_states omits minimum_moves")
	_check(int(bad_states_m.get("root_legal_moves", -1)) == 0, "bad_max_states root_legal_moves == 0")
	_check(int(bad_states_m.get("search_legal_moves", -1)) == 0, "bad_max_states search_legal_moves == 0")
	_check(valid.identity() == valid_id, "valid untouched on INVALID_STATE_BUDGET")

	var bad_timeout_m: Dictionary = PuzzleMetrics.measure(valid, 100, -1, 1024)
	_check_common_shape(bad_timeout_m, 100, -1, 1024, "bad_timeout")
	_check(bad_timeout_m.get("status") == "INVALID_INPUT" and bad_timeout_m.get("reason") == "INVALID_TIMEOUT", "bad_timeout INVALID_TIMEOUT")
	_check(int(bad_timeout_m.get("root_legal_moves", -1)) == 0, "bad_timeout root_legal_moves == 0")

	var bad_mem_m: Dictionary = PuzzleMetrics.measure(valid, 100, 5000, 0)
	_check_common_shape(bad_mem_m, 100, 5000, 0, "bad_memory")
	_check(bad_mem_m.get("status") == "INVALID_INPUT" and bad_mem_m.get("reason") == "INVALID_MEMORY_BOUND", "bad_memory INVALID_MEMORY_BOUND")
	_check(int(bad_mem_m.get("root_legal_moves", -1)) == 0, "bad_memory root_legal_moves == 0")

	var null_tube: GameState = _make_state([[0, 0], []], 4)
	null_tube.tubes[1] = null
	var null_tube_m: Dictionary = PuzzleMetrics.measure(null_tube)
	_check(null_tube_m.get("status") == "INVALID_INPUT" and null_tube_m.get("reason") == "INVALID_TUBE_STATE", "null_tube INVALID_TUBE_STATE")
	_check(int(null_tube_m.get("root_legal_moves", -1)) == 0, "null_tube root_legal_moves == 0")
	_check(int(null_tube_m.get("search_legal_moves", -1)) == 0, "null_tube search_legal_moves == 0")

	var bad_circuit: GameState = _make_state([[0, 1], [1, 0], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 0,
		"target_colour": 0,
	})
	var bad_circuit_id: String = bad_circuit.identity()
	var bad_circuit_before: Dictionary = bad_circuit.circuit.duplicate(true)
	var bad_circuit_m: Dictionary = PuzzleMetrics.measure(bad_circuit)
	_check(bad_circuit_m.get("status") == "INVALID_INPUT" and bad_circuit_m.get("reason") == "INVALID_CIRCUIT", "bad_circuit INVALID_CIRCUIT")
	_check(not bad_circuit_m.has("minimum_moves"), "bad_circuit omits minimum_moves")
	_check(int(bad_circuit_m.get("root_legal_moves", -1)) == 0, "bad_circuit root_legal_moves == 0")
	_check((bad_circuit_m.get("mechanics", {}) as Dictionary).get("active", ["bad"]) == [], "bad_circuit mechanics active empty")
	_check(bad_circuit.identity() == bad_circuit_id and bad_circuit.circuit == bad_circuit_before, "bad_circuit caller untouched")


func _run() -> void:
	_test_solvable_root_and_bfs()
	_test_circuit_latch_root_moves()
	_test_unsolvable_and_exact_cap_boundary()
	_test_unknown_budgets()
	_test_invalid_inputs()
	print("P2_03C_METRICS_TESTS status=%s checks=%d failures=%d" % ["PASS" if failures == 0 else "FAIL", checks, failures])
	quit(0 if failures == 0 else 1)
