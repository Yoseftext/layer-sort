extends SceneTree

const CircuitSolver = preload("res://tools/content/circuit_solver.gd")
var checks: int = 0
var failures: int = 0


func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error("PUZZLE_VALIDATOR_FAIL " + label)


func _verify_circuit_replay(initial: GameState, moves: Array, label: String) -> void:
	var sensor_tube: int = int(initial.circuit.get("sensor_tube", -1))
	var gate_tube: int = int(initial.circuit.get("gate_tube", -1))
	var target_colour: int = int(initial.circuit.get("target_colour", -1))
	check(not initial.circuit_open, label + " starts closed " + initial.level_id)

	var replay_state: GameState = initial
	var replay_valid: bool = true
	var gate_untouched_while_closed: bool = true
	var opened_on_sensor_match: bool = false
	var stayed_open: bool = true
	for move: Variant in moves:
		if not move is Array or move.size() != 2:
			replay_valid = false
			break
		var source: int = int(move[0])
		var destination: int = int(move[1])
		if not replay_state.circuit_open and (source == gate_tube or destination == gate_tube):
			gate_untouched_while_closed = false
		var transition: Dictionary = MoveRules.pour(replay_state, source, destination)
		if not bool(transition.get("ok", false)):
			replay_valid = false
			break
		var next_state: GameState = transition.get("state") as GameState
		if next_state == null:
			replay_valid = false
			break
		if replay_state.circuit_open:
			if not next_state.circuit_open:
				stayed_open = false
		elif next_state.circuit_open:
			opened_on_sensor_match = next_state.tubes[sensor_tube].top() == target_colour
		replay_state = next_state
	check(replay_valid, label + " moves are legal " + initial.level_id)
	check(gate_untouched_while_closed, label + " respects closed gate " + initial.level_id)
	check(opened_on_sensor_match and stayed_open, label + " opens gate on sensor match " + initial.level_id)
	check(replay_valid and WinRules.is_won(replay_state), label + " reaches win " + initial.level_id)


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
		var gate_tube: int = int(state.circuit.get("gate_tube", -1))
		var empty_tube: int = -1
		for tube_index: int in range(state.tubes.size()):
			if state.tubes[tube_index].layers.is_empty():
				empty_tube = tube_index
				break
		check(
			empty_tube != -1 and MoveRules.validate(state, gate_tube, empty_tube) == "GATE_CLOSED",
			"initial gate pour blocked " + state.level_id
		)

		var proof: Dictionary = fixed_solutions.get(state.level_id, {})
		var fixed_moves: Array = proof.get("solution", [])
		var expected_moves: int = int(proof.get("moves", -1))
		check(expected_moves > 0 and fixed_moves.size() == expected_moves, "fixed solution length " + state.level_id)
		_verify_circuit_replay(state, fixed_moves, "fixed solution")

		var result: Dictionary = CircuitSolver.solve(state, 300000, 5000)
		solver_results[state.level_id] = result
		check(result.get("status") == "SOLVABLE", "solver finds a solution " + state.level_id)
		check(
			int(result.get("minimum_moves", -1)) == expected_moves,
			"solver minimum matches fixed solution " + state.level_id
		)
		var solver_moves_var: Variant = result.get("solution", [])
		check(
			solver_moves_var is Array and (solver_moves_var as Array).size() == expected_moves,
			"solver witness length matches minimum " + state.level_id
		)
		if solver_moves_var is Array:
			_verify_circuit_replay(state, solver_moves_var as Array, "solver witness")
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
