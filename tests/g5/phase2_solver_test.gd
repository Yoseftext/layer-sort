extends SceneTree

const PuzzleSolver = preload("res://scripts/domain/puzzle_solver.gd")
const CircuitSolver = preload("res://tools/content/circuit_solver.gd")

var checks: int = 0
var failures: int = 0
var comparison_metrics: Dictionary = {
	"levels": {},
	"unsolvable_and_synthetic": {},
	"bounds": {},
}


func _initialize() -> void:
	call_deferred("_run")


func _check(value: bool, label: String, diag: String = "") -> void:
	checks += 1
	if not value:
		failures += 1
		if diag.is_empty():
			push_error("PHASE2_SOLVER_FAIL " + label)
		else:
			push_error("PHASE2_SOLVER_FAIL %s | %s" % [label, diag])


func _fmt_diag(result: Dictionary) -> String:
	return "status=%s reason=%s min=%s exp=%s vis=%s bytes=%s" % [
		str(result.get("status", "")),
		str(result.get("reason", "")),
		str(result.get("minimum_moves", "")),
		str(result.get("expanded_states", "")),
		str(result.get("visited_states", "")),
		str(result.get("estimated_bytes", "")),
	]


func _summary_fields(result: Dictionary) -> Dictionary:
	var summary: Dictionary = {
		"status": str(result.get("status", "")),
		"expanded_states": int(result.get("expanded_states", -1)),
		"visited_states": int(result.get("visited_states", -1)),
		"estimated_bytes": int(result.get("estimated_bytes", -1)),
		"elapsed_ms": int(result.get("elapsed_ms", -1)),
	}
	if result.has("minimum_moves"):
		summary["minimum_moves"] = int(result.get("minimum_moves", -1))
	if result.has("reason"):
		summary["reason"] = str(result.get("reason", ""))
	return summary


func _solutions_equal(actual: Variant, expected: Array) -> bool:
	if not actual is Array:
		return false
	var actual_arr: Array = actual as Array
	if actual_arr.size() != expected.size():
		return false
	for index: int in range(expected.size()):
		var act_step: Variant = actual_arr[index]
		var exp_step: Array = expected[index] as Array
		if not act_step is Array or (act_step as Array).size() != 2:
			return false
		var step_arr: Array = act_step as Array
		if int(step_arr[0]) != int(exp_step[0]) or int(step_arr[1]) != int(exp_step[1]):
			return false
	return true


func _verify_invalid_immutable(state: GameState, expected_reason: String, label: String, check_circuit: bool = false) -> void:
	var before_identity: String = state.identity()
	var before_circuit: Dictionary = state.circuit.duplicate(true)
	var res: Dictionary = PuzzleSolver.solve(state)
	var diag: String = _fmt_diag(res)
	_check(
		res.get("status") == "INVALID_INPUT" and res.get("reason") == expected_reason,
		label,
		diag
	)
	_check(state.identity() == before_identity, label + " immutable identity", diag)
	if check_circuit:
		_check(state.circuit == before_circuit, label + " immutable circuit", diag)


func _make_state(
	tube_layers: Array,
	capacity: int = 4,
	circuit: Dictionary = {},
	circuit_open: bool = false,
	move_count: int = 0
) -> GameState:
	var state: GameState = GameState.new()
	state.level_id = "synthetic_test"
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


func _verify_replay(initial: GameState, moves: Array, expected_moves: int, label: String) -> void:
	var has_circuit: bool = not initial.circuit.is_empty()
	var sensor_tube: int = int(initial.circuit.get("sensor_tube", -1))
	var gate_tube: int = int(initial.circuit.get("gate_tube", -1))
	var target_colour: int = int(initial.circuit.get("target_colour", -1))

	var replay_state: GameState = initial.copy()
	var session: GameSession = GameSession.new(initial)
	var pour_ok: bool = true
	var session_ok: bool = true
	var gate_untouched_while_closed: bool = true
	var opened_on_sensor_match: bool = not has_circuit or initial.circuit_open
	var stayed_open: bool = true

	for move_index: int in range(moves.size()):
		var move_var: Variant = moves[move_index]
		if not move_var is Array or (move_var as Array).size() != 2:
			pour_ok = false
			session_ok = false
			break
		var move: Array = move_var as Array
		var source: int = int(move[0])
		var destination: int = int(move[1])

		if has_circuit and not replay_state.circuit_open and (source == gate_tube or destination == gate_tube):
			gate_untouched_while_closed = false

		var transition: Dictionary = MoveRules.pour(replay_state, source, destination)
		if not bool(transition.get("ok", false)):
			pour_ok = false
			break
		var next_state: GameState = transition.get("state") as GameState
		if next_state == null:
			pour_ok = false
			break
		if has_circuit:
			if replay_state.circuit_open:
				if not next_state.circuit_open:
					stayed_open = false
			elif next_state.circuit_open:
				opened_on_sensor_match = next_state.tubes[sensor_tube].top() == target_colour
		replay_state = next_state

		var submit_res: Dictionary = session.submit(source, destination)
		if not bool(submit_res.get("ok", false)):
			session_ok = false
			break
		session.finish_animation()

	_check(pour_ok, label + " MoveRules.pour replay valid")
	_check(session_ok, label + " GameSession.submit replay valid")
	_check(pour_ok and WinRules.is_won(replay_state), label + " MoveRules replay reaches win")
	_check(
		session_ok and WinRules.is_won(session.snapshot()) and session.snapshot().move_count == initial.move_count + expected_moves,
		label + " GameSession replay reaches win with expected move_count"
	)
	if has_circuit:
		_check(gate_untouched_while_closed, label + " respects closed gate")
		_check(opened_on_sensor_match and stayed_open, label + " opens gate on sensor match and stays open")


func _test_shipped_levels() -> void:
	var fixed_solutions: Dictionary = {}
	var solutions_file: FileAccess = FileAccess.open("res://tests/campaign/solutions.json", FileAccess.READ)
	if solutions_file != null:
		var parsed: Variant = JSON.parse_string(solutions_file.get_as_text())
		if parsed is Dictionary:
			fixed_solutions = parsed as Dictionary
		solutions_file.close()
	_check(not fixed_solutions.is_empty(), "campaign solutions.json loads")

	var level_metrics: Dictionary = comparison_metrics["levels"] as Dictionary
	for level_num: int in range(1, 21):
		var path: String = "res://content/levels/level_%03d.json" % level_num
		var loaded: Dictionary = LevelLoader.read_file(path)
		_check(bool(loaded.get("ok", false)), "level loads " + str(level_num))
		if not bool(loaded.get("ok", false)):
			continue
		var state: GameState = loaded.get("state") as GameState
		_check(state != null, "level state non-null " + str(level_num))
		if state == null:
			continue

		var before_identity: String = state.identity()
		var before_circuit: Dictionary = state.circuit.duplicate(true)
		var result: Dictionary = PuzzleSolver.solve(state)
		var diag: String = _fmt_diag(result)
		_check(state.identity() == before_identity, "initial state immutable " + state.level_id, diag)
		_check(state.circuit == before_circuit, "initial circuit immutable " + state.level_id, diag)
		_check(result.get("status") == "SOLVABLE", "level solvable " + state.level_id, diag)
		_check(bool(result.get("optimal", false)), "level optimal flag true " + state.level_id, diag)

		var proof: Dictionary = fixed_solutions.get(state.level_id, {}) as Dictionary
		var expected_moves: int = int(proof.get("moves", -1))
		_check(expected_moves > 0, "solutions.json has moves for " + state.level_id)
		_check(
			int(result.get("minimum_moves", -1)) == expected_moves,
			"minimum_moves matches solutions.json " + state.level_id,
			diag + " expected=" + str(expected_moves)
		)

		var solution_var: Variant = result.get("solution")
		_check(
			solution_var is Array and (solution_var as Array).size() == expected_moves,
			"solution length matches minimum_moves " + state.level_id,
			diag
		)
		if solution_var is Array:
			_verify_replay(state, solution_var as Array, expected_moves, state.level_id)

		var is_circuit: bool = level_num in [15, 17, 19]
		var entry: Dictionary = {
			"mode": "circuit" if is_circuit else "classic",
			"status": str(result.get("status", "")),
			"minimum_moves": int(result.get("minimum_moves", -1)),
			"expected_moves": expected_moves,
			"expanded_states": int(result.get("expanded_states", -1)),
			"visited_states": int(result.get("visited_states", -1)),
			"estimated_bytes": int(result.get("estimated_bytes", -1)),
			"elapsed_ms": int(result.get("elapsed_ms", -1)),
		}

		if is_circuit:
			_check(not state.circuit.is_empty(), "circuit level has circuit definition " + state.level_id)
			var circuit_res: Dictionary = CircuitSolver.solve(state, 300000, 5000)
			var circuit_diag: String = _fmt_diag(circuit_res)
			_check(circuit_res.get("status") == "SOLVABLE", "CircuitSolver solves " + state.level_id, circuit_diag)
			_check(
				int(result.get("minimum_moves", -1)) == int(circuit_res.get("minimum_moves", -2)),
				"PuzzleSolver matches CircuitSolver minimum_moves " + state.level_id,
				diag + " circuit_min=" + str(circuit_res.get("minimum_moves", -2))
			)
			entry["circuit_solver_minimum_moves"] = int(circuit_res.get("minimum_moves", -1))
			entry["circuit_solver_expanded_states"] = int(circuit_res.get("expanded_states", -1))
			entry["circuit_solver_visited_states"] = int(circuit_res.get("visited_states", -1))
			entry["circuit_solver_elapsed_ms"] = int(circuit_res.get("elapsed_ms", -1))
		else:
			_check(state.circuit.is_empty(), "classic level has empty circuit " + state.level_id)

		level_metrics[state.level_id] = entry


func _test_already_won() -> void:
	var classic_won: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1], []], 4)
	var classic_id: String = classic_won.identity()
	var classic_res: Dictionary = PuzzleSolver.solve(classic_won)
	var classic_diag: String = _fmt_diag(classic_res)
	_check(
		classic_res.get("status") == "SOLVABLE"
		and bool(classic_res.get("optimal", false))
		and int(classic_res.get("minimum_moves", -1)) == 0
		and (classic_res.get("solution", [1]) as Array).is_empty(),
		"already-won classic returns 0-move SOLVABLE",
		classic_diag
	)
	_check(classic_won.identity() == classic_id, "already-won classic immutable", classic_diag)

	var circuit_def: Dictionary = {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 0
	}
	var circuit_won: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1], []], 4, circuit_def, true)
	var circuit_id: String = circuit_won.identity()
	var circuit_before: Dictionary = circuit_won.circuit.duplicate(true)
	var circuit_res: Dictionary = PuzzleSolver.solve(circuit_won)
	var circuit_diag: String = _fmt_diag(circuit_res)
	_check(
		circuit_res.get("status") == "SOLVABLE"
		and bool(circuit_res.get("optimal", false))
		and int(circuit_res.get("minimum_moves", -1)) == 0
		and (circuit_res.get("solution", [1]) as Array).is_empty(),
		"already-won open circuit returns 0-move SOLVABLE",
		circuit_diag
	)
	_check(circuit_won.identity() == circuit_id, "already-won circuit immutable identity", circuit_diag)
	_check(circuit_won.circuit == circuit_before, "already-won circuit immutable circuit", circuit_diag)


func _test_invalid_inputs() -> void:
	var valid: GameState = _make_state([[0, 0, 1, 1], [1, 1, 0, 0], []], 4)
	var valid_id: String = valid.identity()

	var null_res: Dictionary = PuzzleSolver.solve(null)
	_check(
		null_res.get("status") == "INVALID_INPUT" and null_res.get("reason") == "NULL_STATE",
		"rejects null state",
		_fmt_diag(null_res)
	)

	var bad_budget: Dictionary = PuzzleSolver.solve(valid, 0, 5000)
	_check(
		bad_budget.get("status") == "INVALID_INPUT" and bad_budget.get("reason") == "INVALID_STATE_BUDGET",
		"rejects max_states < 1",
		_fmt_diag(bad_budget)
	)
	_check(valid.identity() == valid_id, "valid state immutable on INVALID_STATE_BUDGET")

	var bad_timeout: Dictionary = PuzzleSolver.solve(valid, 100, -1)
	_check(
		bad_timeout.get("status") == "INVALID_INPUT" and bad_timeout.get("reason") == "INVALID_TIMEOUT",
		"rejects timeout_ms < 0",
		_fmt_diag(bad_timeout)
	)
	_check(valid.identity() == valid_id, "valid state immutable on INVALID_TIMEOUT")

	var bad_mem: Dictionary = PuzzleSolver.solve(valid, 100, 5000, 0)
	_check(
		bad_mem.get("status") == "INVALID_INPUT" and bad_mem.get("reason") == "INVALID_MEMORY_BOUND",
		"rejects max_memory_bytes < 1",
		_fmt_diag(bad_mem)
	)
	_check(valid.identity() == valid_id, "valid state immutable on INVALID_MEMORY_BOUND")

	_verify_invalid_immutable(_make_state([[0], [0]], 0), "INVALID_CAPACITY", "rejects capacity < 1")
	_verify_invalid_immutable(_make_state([[0, 0]], 4), "INVALID_TUBES", "rejects < 2 tubes")
	_verify_invalid_immutable(_make_state([[0, 0, 1, 1], [1, 1, 0, 0], []], 4, {}, false, -1), "INVALID_MOVE_COUNT", "rejects negative move_count")
	_verify_invalid_immutable(_make_state([[], [], []], 4), "EMPTY_BOARD", "rejects empty board")
	_verify_invalid_immutable(_make_state([[0, 0, 0, 0, 0], []], 4), "INVALID_TUBE_STATE", "rejects tube overflow")
	_verify_invalid_immutable(_make_state([[0, -1], []], 4), "INVALID_TUBE_STATE", "rejects negative colour")

	var null_tube: GameState = _make_state([[0, 0], []], 4)
	null_tube.tubes[1] = null
	var null_tube_res: Dictionary = PuzzleSolver.solve(null_tube)
	_check(
		null_tube_res.get("status") == "INVALID_INPUT" and null_tube_res.get("reason") == "INVALID_TUBE_STATE",
		"rejects null tube",
		_fmt_diag(null_tube_res)
	)

	_verify_invalid_immutable(_make_state([[0, 1], [1, 0], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 1,
		"gate_tube": 1,
		"target_colour": 0
	}), "INVALID_CIRCUIT", "rejects sensor_tube == gate_tube", true)

	_verify_invalid_immutable(_make_state([[0, 1], [1, 0], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 0,
		"extra": 1
	}), "INVALID_CIRCUIT", "rejects circuit with extra keys", true)

	_verify_invalid_immutable(_make_state([[0, 1], [1, 0], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 5,
		"target_colour": 0
	}), "INVALID_CIRCUIT", "rejects out-of-range gate_tube", true)

	_verify_invalid_immutable(_make_state([[0, 1], [1, 0], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0.5,
		"gate_tube": 1,
		"target_colour": 0
	}), "INVALID_CIRCUIT", "rejects fractional sensor_tube", true)


func _test_unsolvable_and_bounds() -> void:
	var synth_metrics: Dictionary = comparison_metrics["unsolvable_and_synthetic"] as Dictionary
	var bounds_metrics: Dictionary = comparison_metrics["bounds"] as Dictionary

	# Positive synthetic Classic board (3 colours, 1 empty tube).
	var classic_pos: GameState = _make_state([[0, 1, 2, 0], [1, 2, 0, 1], [2, 0, 1, 2], []], 4)
	var classic_pos_id: String = classic_pos.identity()
	var classic_pos_res: Dictionary = PuzzleSolver.solve(classic_pos)
	var classic_pos_diag: String = _fmt_diag(classic_pos_res)
	var expected_pos_solution: Array = [[0, 3], [2, 0], [1, 2], [1, 3], [0, 1], [2, 0], [2, 3], [1, 2], [0, 1], [0, 3]]
	_check(classic_pos.identity() == classic_pos_id, "classic_3c_1empty_solvable immutable", classic_pos_diag)
	_check(classic_pos_res.get("status") == "SOLVABLE", "classic_3c_1empty_solvable is SOLVABLE", classic_pos_diag)
	_check(bool(classic_pos_res.get("optimal", false)), "classic_3c_1empty_solvable optimal flag true", classic_pos_diag)
	_check(int(classic_pos_res.get("minimum_moves", -1)) == 10, "classic_3c_1empty_solvable minimum_moves == 10", classic_pos_diag)
	_check(
		_solutions_equal(classic_pos_res.get("solution"), expected_pos_solution),
		"classic_3c_1empty_solvable matches expected 10-move solution",
		classic_pos_diag
	)
	if classic_pos_res.get("solution") is Array:
		_verify_replay(classic_pos, classic_pos_res.get("solution") as Array, 10, "classic_3c_1empty_solvable")
	synth_metrics["classic_3c_1empty_solvable"] = _summary_fields(classic_pos_res)

	# Validated unsolvable Classic board 1 (3 colours, 1 empty tube).
	var unsolv_3c_load: Dictionary = LevelLoader.from_data({
		"schema_version": 1,
		"level_id": "classic_unsolvable_fixture",
		"content_version": 1,
		"capacity": 4,
		"palette": ["coral", "teal", "amber"],
		"tubes_bottom_to_top": [[0, 1, 2, 0], [0, 1, 2, 0], [1, 2, 1, 2], []],
		"mechanics": []
	})
	_check(bool(unsolv_3c_load.get("ok", false)), "classic_unsolvable_fixture loads via LevelLoader.from_data")
	var unsolv_3c_state: GameState = unsolv_3c_load.get("state") as GameState
	_check(unsolv_3c_state != null, "classic_unsolvable_fixture state non-null")
	if unsolv_3c_state != null:
		var unsolv_3c_id: String = unsolv_3c_state.identity()
		var unsolv_3c_res: Dictionary = PuzzleSolver.solve(unsolv_3c_state)
		var unsolv_3c_diag: String = _fmt_diag(unsolv_3c_res)
		_check(unsolv_3c_res.get("status") == "UNSOLVABLE", "classic_unsolvable_fixture is UNSOLVABLE", unsolv_3c_diag)
		_check(unsolv_3c_state.identity() == unsolv_3c_id, "classic_unsolvable_fixture immutable", unsolv_3c_diag)
		synth_metrics["classic_unsolvable_3c"] = _summary_fields(unsolv_3c_res)

	# Validated unsolvable Classic board 2 (operator-verified 4 colours, 1 empty tube).
	var unsolv_4c_load: Dictionary = LevelLoader.from_data({
		"schema_version": 1,
		"level_id": "classic_unsolvable_4c_fixture",
		"content_version": 1,
		"capacity": 4,
		"palette": ["coral", "teal", "amber", "cobalt"],
		"tubes_bottom_to_top": [[2, 0, 1, 2], [0, 3, 3, 1], [1, 2, 3, 3], [2, 0, 1, 0], []],
		"mechanics": []
	})
	_check(bool(unsolv_4c_load.get("ok", false)), "classic_unsolvable_4c_fixture loads via LevelLoader.from_data")
	var unsolv_4c_state: GameState = unsolv_4c_load.get("state") as GameState
	_check(unsolv_4c_state != null, "classic_unsolvable_4c_fixture state non-null")
	if unsolv_4c_state != null:
		var unsolv_4c_id: String = unsolv_4c_state.identity()
		var unsolv_4c_res: Dictionary = PuzzleSolver.solve(unsolv_4c_state)
		var unsolv_4c_diag: String = _fmt_diag(unsolv_4c_res)
		_check(unsolv_4c_res.get("status") == "UNSOLVABLE", "classic_unsolvable_4c_fixture is UNSOLVABLE", unsolv_4c_diag)
		_check(unsolv_4c_state.identity() == unsolv_4c_id, "classic_unsolvable_4c_fixture immutable", unsolv_4c_diag)
		synth_metrics["classic_unsolvable_4c"] = _summary_fields(unsolv_4c_res)

	var circuit_unsolvable: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1], [], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 1
	})
	var circuit_unsolvable_id: String = circuit_unsolvable.identity()
	var circuit_unsolvable_def: Dictionary = circuit_unsolvable.circuit.duplicate(true)
	var circuit_res: Dictionary = PuzzleSolver.solve(circuit_unsolvable)
	var circuit_diag: String = _fmt_diag(circuit_res)
	_check(circuit_res.get("status") == "UNSOLVABLE", "locked circuit board is UNSOLVABLE", circuit_diag)
	_check(circuit_unsolvable.identity() == circuit_unsolvable_id, "locked circuit board immutable identity", circuit_diag)
	_check(circuit_unsolvable.circuit == circuit_unsolvable_def, "locked circuit board immutable circuit", circuit_diag)
	synth_metrics["circuit_unsolvable"] = _summary_fields(circuit_res)

	var loaded_15: Dictionary = LevelLoader.read_file("res://content/levels/level_015.json")
	var loaded_19: Dictionary = LevelLoader.read_file("res://content/levels/level_019.json")
	_check(bool(loaded_15.get("ok", false)) and bool(loaded_19.get("ok", false)), "levels 15 and 19 load for bounds tests")
	var state_15: GameState = loaded_15.get("state") as GameState
	var state_19: GameState = loaded_19.get("state") as GameState
	_check(state_15 != null and state_19 != null, "levels 15 and 19 states non-null for bounds tests")
	if state_15 == null or state_19 == null:
		return
	var id_15: String = state_15.identity()
	var circ_15: Dictionary = state_15.circuit.duplicate(true)
	var id_19: String = state_19.identity()
	var circ_19: Dictionary = state_19.circuit.duplicate(true)

	var timeout_res: Dictionary = PuzzleSolver.solve(state_15, 300000, 0)
	var timeout_diag: String = _fmt_diag(timeout_res)
	_check(
		timeout_res.get("status") == "UNKNOWN"
		and timeout_res.get("reason") == "TIMEOUT"
		and int(timeout_res.get("expanded_states", -1)) == 0
		and int(timeout_res.get("visited_states", -1)) == 1,
		"timeout_ms=0 returns UNKNOWN TIMEOUT with 0 expanded and 1 visited",
		timeout_diag
	)
	_check(state_15.identity() == id_15 and state_15.circuit == circ_15, "state_15 immutable after TIMEOUT", timeout_diag)
	bounds_metrics["timeout_0ms_level_015"] = _summary_fields(timeout_res)

	var budget_res: Dictionary = PuzzleSolver.solve(state_19, 1, 5000)
	var budget_diag: String = _fmt_diag(budget_res)
	_check(
		budget_res.get("status") == "UNKNOWN"
		and budget_res.get("reason") == "STATE_BUDGET"
		and int(budget_res.get("expanded_states", -1)) == 1
		and int(budget_res.get("visited_states", -1)) == 1,
		"max_states=1 returns UNKNOWN STATE_BUDGET with expanded == 1 and visited == 1",
		budget_diag
	)
	_check(state_19.identity() == id_19 and state_19.circuit == circ_19, "state_19 immutable after STATE_BUDGET", budget_diag)
	bounds_metrics["max_states_1_level_019"] = _summary_fields(budget_res)

	if unsolv_3c_state != null:
		var exact_cap_res: Dictionary = PuzzleSolver.solve(unsolv_3c_state, 7, 5000)
		var exact_cap_diag: String = _fmt_diag(exact_cap_res)
		_check(
			exact_cap_res.get("status") == "UNSOLVABLE"
			and int(exact_cap_res.get("visited_states", -1)) == 7,
			"max_states=7 on unsolv_3c_state returns UNSOLVABLE with visited == 7",
			exact_cap_diag
		)
		bounds_metrics["exact_cap_7_unsolvable_3c"] = _summary_fields(exact_cap_res)

		var below_cap_res: Dictionary = PuzzleSolver.solve(unsolv_3c_state, 6, 5000)
		var below_cap_diag: String = _fmt_diag(below_cap_res)
		_check(
			below_cap_res.get("status") == "UNKNOWN"
			and below_cap_res.get("reason") == "STATE_BUDGET"
			and int(below_cap_res.get("visited_states", -1)) == 6,
			"max_states=6 on unsolv_3c_state returns UNKNOWN STATE_BUDGET with visited == 6",
			below_cap_diag
		)
		bounds_metrics["below_cap_6_unsolvable_3c"] = _summary_fields(below_cap_res)

	var mem_immediate: Dictionary = PuzzleSolver.solve(state_19, 300000, 5000, 1)
	var mem_imm_diag: String = _fmt_diag(mem_immediate)
	_check(
		mem_immediate.get("status") == "UNKNOWN"
		and mem_immediate.get("reason") == "MEMORY_BUDGET"
		and int(mem_immediate.get("expanded_states", -1)) == 0
		and int(mem_immediate.get("visited_states", -1)) == 0
		and int(mem_immediate.get("estimated_bytes", -1)) == 0,
		"max_memory_bytes=1 returns UNKNOWN MEMORY_BUDGET before admitting start state",
		mem_imm_diag
	)
	_check(state_19.identity() == id_19 and state_19.circuit == circ_19, "state_19 immutable after MEMORY_BUDGET(1)", mem_imm_diag)
	bounds_metrics["max_memory_1_level_019"] = _summary_fields(mem_immediate)

	var mem_mid: Dictionary = PuzzleSolver.solve(state_19, 300000, 5000, 2048)
	var mem_mid_diag: String = _fmt_diag(mem_mid)
	_check(
		mem_mid.get("status") == "UNKNOWN"
		and mem_mid.get("reason") == "MEMORY_BUDGET"
		and int(mem_mid.get("expanded_states", 0)) >= 1
		and int(mem_mid.get("estimated_bytes", -1)) > 0
		and int(mem_mid.get("estimated_bytes", -1)) <= 2048,
		"mid max_memory_bytes=2048 expands then stops within budget with UNKNOWN MEMORY_BUDGET",
		mem_mid_diag
	)
	_check(state_19.identity() == id_19 and state_19.circuit == circ_19, "state_19 immutable after MEMORY_BUDGET(2048)", mem_mid_diag)
	bounds_metrics["max_memory_2048_level_019"] = _summary_fields(mem_mid)


func _test_circuit_role_identity_and_invariants() -> void:
	# Identical tubes, only Circuit role indices change.
	var tubes: Array = [[0, 0, 0, 0], [1, 1, 1, 1], [2, 2, 2, 2], []]
	var role_sensor_0: GameState = _make_state(tubes, 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 2
	})
	var role_sensor_3: GameState = _make_state(tubes, 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 3,
		"gate_tube": 1,
		"target_colour": 2
	})
	var role_gate_2: GameState = _make_state(tubes, 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 2,
		"target_colour": 2
	})

	var res_0: Dictionary = PuzzleSolver.solve(role_sensor_0)
	var res_3: Dictionary = PuzzleSolver.solve(role_sensor_3)
	var res_g2: Dictionary = PuzzleSolver.solve(role_gate_2)
	_check(res_0.get("status") == "SOLVABLE" and int(res_0.get("minimum_moves", -1)) == 2, "sensor_tube=0 solves in 2 moves", _fmt_diag(res_0))
	_check(res_3.get("status") == "SOLVABLE" and int(res_3.get("minimum_moves", -1)) == 1, "sensor_tube=3 solves in 1 move", _fmt_diag(res_3))
	_check(res_g2.get("status") == "UNSOLVABLE", "gate_tube=2 holding target colour is UNSOLVABLE", _fmt_diag(res_g2))

	# move_count irrelevance + determinism on Classic (level 5) and Circuit (level 15).
	for level_num: int in [5, 15]:
		var loaded: Dictionary = LevelLoader.read_file("res://content/levels/level_%03d.json" % level_num)
		var base_state: GameState = loaded.get("state") as GameState
		var shifted_state: GameState = base_state.copy()
		shifted_state.move_count = 37

		var r1: Dictionary = PuzzleSolver.solve(base_state)
		var r2: Dictionary = PuzzleSolver.solve(base_state)
		var r_shifted: Dictionary = PuzzleSolver.solve(shifted_state)

		_check(
			r1.get("status") == "SOLVABLE"
			and r1.get("status") == r2.get("status")
			and int(r1.get("minimum_moves", -1)) == int(r2.get("minimum_moves", -2))
			and r1.get("solution") == r2.get("solution")
			and int(r1.get("expanded_states", -1)) == int(r2.get("expanded_states", -2))
			and int(r1.get("visited_states", -1)) == int(r2.get("visited_states", -2)),
			"solver deterministic on level " + str(level_num),
			_fmt_diag(r1)
		)
		_check(
			r_shifted.get("status") == r1.get("status")
			and int(r_shifted.get("minimum_moves", -1)) == int(r1.get("minimum_moves", -2))
			and r_shifted.get("solution") == r1.get("solution")
			and int(r_shifted.get("expanded_states", -1)) == int(r1.get("expanded_states", -2))
			and int(r_shifted.get("visited_states", -1)) == int(r1.get("visited_states", -2)),
			"move_count irrelevant to solver on level " + str(level_num),
			_fmt_diag(r_shifted)
		)


func _run() -> void:
	_test_shipped_levels()
	_test_already_won()
	_test_invalid_inputs()
	_test_unsolvable_and_bounds()
	_test_circuit_role_identity_and_invariants()
	print("P2_03A_COMPARISON_JSON=" + JSON.stringify(comparison_metrics))
	print("P2_03A_SOLVER_TESTS status=%s checks=%d failures=%d" % ["PASS" if failures == 0 else "FAIL", checks, failures])
	quit(0 if failures == 0 else 1)
