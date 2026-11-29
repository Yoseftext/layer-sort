extends SceneTree

const CircuitSolver = preload("res://tools/content/circuit_solver.gd")
var checks: int = 0
var failures: int = 0


func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error("PUZZLE_VALIDATOR_FAIL " + label)


func _initialize() -> void:
	var solver_results: Dictionary = {}
	var fixed_solutions: Dictionary = {}
	var solutions_file: FileAccess = FileAccess.open("res://tests/campaign/solutions.json", FileAccess.READ)
	if solutions_file != null:
		var parsed_solutions: Variant = JSON.parse_string(solutions_file.get_as_text())
		if parsed_solutions is Dictionary:
			fixed_solutions = parsed_solutions
		solutions_file.close()
	check(not fixed_solutions.is_empty(), "fixed campaign solutions load")
	var timeout_state: GameState = null
	var budget_state: GameState = null

	for level_id: int in [15, 17, 19]:
		var path: String = "res://content/levels/level_%03d.json" % level_id
		var loaded: Dictionary = LevelLoader.read_file(path)
		check(bool(loaded.get("ok", false)), "Circuit level loads " + str(level_id))
		if not bool(loaded.get("ok", false)):
			continue
		var state: GameState = loaded.get("state") as GameState
		check(state != null and not state.circuit.is_empty(), "Circuit definition exists " + str(level_id))
		if state == null:
			continue
		var proof: Dictionary = fixed_solutions.get(state.level_id, {})
		var fixed_moves: Array = proof.get("solution", [])
		var expected_moves: int = int(proof.get("moves", -1))
		check(expected_moves > 0 and fixed_moves.size() == expected_moves, "fixed solution length " + state.level_id)

		var replay_state: GameState = state
		var replay_valid: bool = true
		for move: Variant in fixed_moves:
			if not move is Array or move.size() != 2:
				replay_valid = false
				break
			var transition: Dictionary = MoveRules.pour(replay_state, int(move[0]), int(move[1]))
			if not bool(transition.get("ok", false)):
				replay_valid = false
				break
			replay_state = transition.get("state") as GameState
		check(replay_valid, "fixed solution moves are legal " + state.level_id)
		check(replay_valid and WinRules.is_won(replay_state), "fixed solution reaches win " + state.level_id)

		var result: Dictionary = CircuitSolver.solve(state, 300000, 5000)
		solver_results[state.level_id] = result
		check(result.get("status") == "SOLVABLE", "solver finds a solution " + state.level_id)
		check(
			int(result.get("minimum_moves", -1)) == expected_moves,
			"solver minimum matches fixed solution " + state.level_id
		)
		if level_id == 15:
			timeout_state = state
		elif level_id == 19:
			budget_state = state

	var unsolvable_fixture: Dictionary = {
		"schema_version": 1,
		"level_id": "circuit_unsolvable_fixture",
		"content_version": 1,
		"capacity": 4,
		"palette": ["coral", "teal"],
		"tubes_bottom_to_top": [
			[0, 0, 0, 0],
			[1, 1, 1, 1],
			[],
			[]
		],
		"mechanics": [{
			"name": "layer_circuit",
			"version": 1,
			"sensor_tube": 0,
			"gate_tube": 1,
			"target_colour": 1
		}]
	}
	var parsed_fixture: Dictionary = LevelLoader.from_data(unsolvable_fixture)
	check(bool(parsed_fixture.get("ok", false)), "deliberately unsolvable fixture passes strict parser")
	var unsolvable_result: Dictionary = {"status": "NOT_RUN"}
	if bool(parsed_fixture.get("ok", false)):
		unsolvable_result = CircuitSolver.solve(parsed_fixture.state, 300000, 5000)
		check(unsolvable_result.get("status") == "UNSOLVABLE", "locked target colour cannot activate sensor")

	var timeout_result: Dictionary = {"status": "NOT_RUN"}
	if timeout_state != null:
		timeout_result = CircuitSolver.solve(timeout_state, 300000, 0)
		check(
			timeout_result.get("status") == "UNKNOWN" and timeout_result.get("reason") == "TIMEOUT",
			"timeout returns UNKNOWN"
		)
		check(int(timeout_result.get("expanded_states", -1)) == 0, "timeout stops before expansion")

	var budget_result: Dictionary = {"status": "NOT_RUN"}
	if budget_state != null:
		budget_result = CircuitSolver.solve(budget_state, 1, 5000)
		check(
			budget_result.get("status") == "UNKNOWN" and budget_result.get("reason") == "STATE_BUDGET",
			"state budget returns UNKNOWN"
		)

	var report: Dictionary = {
		"status": "PASS" if failures == 0 else "FAIL",
		"checks": checks,
		"failures": failures,
		"levels": solver_results,
		"unsolvable_fixture": unsolvable_result,
		"timeout": timeout_result,
		"state_budget": budget_result
	}
	print(JSON.stringify(report))
	quit(0 if failures == 0 else 1)
