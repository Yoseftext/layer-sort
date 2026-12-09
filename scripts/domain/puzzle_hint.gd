extends RefCounted

## Read-only, verified Hint API for Classic and Circuit GameState snapshots.
## Never mutates caller snapshots, GameSession instances, or witness inputs.
const PuzzleSolver = preload("res://scripts/domain/puzzle_solver.gd")
const RULES_VERSION: String = "layer_sort_rules_v1"


class VerifiedWitness extends RefCounted:
	var _puzzle_id: String = ""
	var _content_version: int = 0
	var _rules_fingerprint: String = ""
	var _initial_state: GameState = null
	var _moves: Array = []


	func _init(
		puzzle_id: String,
		content_version: int,
		rules_fingerprint: String,
		initial_state: GameState,
		moves: Array
	) -> void:
		_puzzle_id = puzzle_id
		_content_version = content_version
		_rules_fingerprint = rules_fingerprint
		_initial_state = initial_state.copy() if initial_state != null else null
		_moves = []
		for step_var: Variant in moves:
			if step_var is Array and (step_var as Array).size() == 2:
				var step: Array = step_var as Array
				var pair: Array[int] = [int(step[0]), int(step[1])]
				_moves.append(pair)


	func get_puzzle_id() -> String:
		return _puzzle_id


	func get_content_version() -> int:
		return _content_version


	func get_rules_fingerprint() -> String:
		return _rules_fingerprint


	func get_move_count() -> int:
		return _moves.size()


	func get_moves_copy() -> Array:
		var copied: Array = []
		for step_var: Variant in _moves:
			var step: Array = step_var as Array
			var pair: Array[int] = [int(step[0]), int(step[1])]
			copied.append(pair)
		return copied


	func get_initial_state_copy() -> GameState:
		return _initial_state.copy() if _initial_state != null else null


static func compute_rules_fingerprint(state: GameState) -> String:
	if not _validate_state_structure(state).is_empty():
		return ""
	if state.circuit.is_empty():
		return "%s|cap=%d|tubes=%d|circuit=none" % [
			RULES_VERSION,
			state.capacity,
			state.tubes.size(),
		]
	return "%s|cap=%d|tubes=%d|circuit=%s:%d:s=%d:g=%d:t=%d" % [
		RULES_VERSION,
		state.capacity,
		state.tubes.size(),
		str(state.circuit["name"]),
		int(state.circuit["version"]),
		int(state.circuit["sensor_tube"]),
		int(state.circuit["gate_tube"]),
		int(state.circuit["target_colour"]),
	]


static func build_witness(initial_state: GameState, moves: Array) -> Dictionary:
	var struct_reason: String = _validate_state_structure(initial_state)
	if not struct_reason.is_empty():
		return {"ok": false, "reason": struct_reason}
	if initial_state.content_version < 1:
		return {"ok": false, "reason": "INVALID_CONTENT_VERSION"}
	if initial_state.puzzle_id.is_empty():
		return {"ok": false, "reason": "MISSING_PUZZLE_ID"}
	if WinRules.is_won(initial_state):
		return {"ok": false, "reason": "ALREADY_WON"}
	if moves.is_empty():
		return {"ok": false, "reason": "EMPTY_MOVES"}

	var parsed_moves: Dictionary = _parse_moves_array(moves)
	if not bool(parsed_moves.get("ok", false)):
		return {"ok": false, "reason": str(parsed_moves.get("reason", "INVALID_MOVE_FORMAT"))}

	var clean_moves: Array = parsed_moves["moves"] as Array
	var sim: GameState = initial_state.copy()
	for step_index: int in range(clean_moves.size()):
		var step: Array = clean_moves[step_index] as Array
		var transition: Dictionary = MoveRules.pour(sim, int(step[0]), int(step[1]))
		if not bool(transition.get("ok", false)):
			return {"ok": false, "reason": "ILLEGAL_WITNESS_MOVE"}
		var next_state: GameState = transition.get("state") as GameState
		if next_state == null:
			return {"ok": false, "reason": "ILLEGAL_WITNESS_MOVE"}
		sim = next_state
		if step_index < clean_moves.size() - 1 and WinRules.is_won(sim):
			return {"ok": false, "reason": "NONWINNING_WITNESS"}

	if not WinRules.is_won(sim):
		return {"ok": false, "reason": "NONWINNING_WITNESS"}

	var fingerprint: String = compute_rules_fingerprint(initial_state)
	var witness: VerifiedWitness = VerifiedWitness.new(
		initial_state.puzzle_id,
		initial_state.content_version,
		fingerprint,
		initial_state,
		clean_moves
	)
	return {"ok": true, "witness": witness}


static func get_hint(
	snapshot: GameState,
	witness: Variant = null,
	max_states: int = PuzzleSolver.DEFAULT_MAX_STATES,
	timeout_ms: int = PuzzleSolver.DEFAULT_TIMEOUT_MS,
	max_memory_bytes: int = PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES,
	allow_solver_fallback: bool = true
) -> Dictionary:
	var input_reason: String = _validate_hint_input(snapshot, max_states, timeout_ms, max_memory_bytes)
	if not input_reason.is_empty():
		return {
			"status": "INVALID_INPUT",
			"reason": input_reason,
			"has_hint": false,
			"hint_origin": "NONE",
			"witness_status": "NONE",
			"witness_reason": "",
		}

	if WinRules.is_won(snapshot):
		return {
			"status": "ALREADY_WON",
			"reason": "ALREADY_WON",
			"has_hint": false,
			"hint_origin": "NONE",
			"witness_status": "NONE",
			"witness_reason": "",
		}

	var witness_status: String = "NONE"
	var witness_reason: String = ""
	var has_witness: bool = witness != null and not (witness is Dictionary and (witness as Dictionary).is_empty())
	if has_witness:
		var witness_res: Dictionary = _match_and_verify_witness(snapshot, witness)
		if bool(witness_res.get("matched", false)):
			var source_tube: int = int(witness_res["source_tube"])
			var destination_tube: int = int(witness_res["destination_tube"])
			var move_pair: Array[int] = [source_tube, destination_tube]
			return {
				"status": "HINT_AVAILABLE",
				"reason": "",
				"has_hint": true,
				"move": move_pair,
				"source_tube": source_tube,
				"destination_tube": destination_tube,
				"hint_origin": "PRECOMPUTED_WITNESS",
				"witness_status": "MATCHED",
				"witness_reason": "",
				"matched_step": int(witness_res["matched_step"]),
				"remaining_moves": int(witness_res["remaining_moves"]),
			}
		witness_status = str(witness_res.get("witness_status", "REJECTED"))
		witness_reason = str(witness_res.get("witness_reason", "INVALID_WITNESS"))

	if not allow_solver_fallback:
		return {
			"status": "UNKNOWN",
			"reason": "NO_VERIFIED_WITNESS",
			"has_hint": false,
			"hint_origin": "NONE",
			"witness_status": witness_status,
			"witness_reason": witness_reason,
		}

	var solver_res: Dictionary = PuzzleSolver.solve(snapshot.copy(), max_states, timeout_ms, max_memory_bytes)
	var solver_summary: Dictionary = _build_solver_summary(solver_res)
	var solver_status: String = str(solver_res.get("status", ""))

	if solver_status == "SOLVABLE":
		var solution_var: Variant = solver_res.get("solution")
		if not solution_var is Array or (solution_var as Array).is_empty():
			return {
				"status": "UNKNOWN",
				"reason": "INVALID_SOLVER_SOLUTION",
				"has_hint": false,
				"hint_origin": "NONE",
				"witness_status": witness_status,
				"witness_reason": witness_reason,
				"solver": solver_summary,
			}
		var solution_arr: Array = solution_var as Array
		var parsed_first: Dictionary = _parse_move_pair(solution_arr[0])
		if not bool(parsed_first.get("ok", false)):
			return {
				"status": "UNKNOWN",
				"reason": "INVALID_SOLVER_SOLUTION",
				"has_hint": false,
				"hint_origin": "NONE",
				"witness_status": witness_status,
				"witness_reason": witness_reason,
				"solver": solver_summary,
			}
		var src: int = int(parsed_first["source"])
		var dst: int = int(parsed_first["destination"])
		if not MoveRules.validate(snapshot, src, dst).is_empty():
			return {
				"status": "UNKNOWN",
				"reason": "INVALID_SOLVER_SOLUTION",
				"has_hint": false,
				"hint_origin": "NONE",
				"witness_status": witness_status,
				"witness_reason": witness_reason,
				"solver": solver_summary,
			}
		var solver_move: Array[int] = [src, dst]
		return {
			"status": "HINT_AVAILABLE",
			"reason": "",
			"has_hint": true,
			"move": solver_move,
			"source_tube": src,
			"destination_tube": dst,
			"hint_origin": "BOUNDED_SOLVER",
			"witness_status": witness_status,
			"witness_reason": witness_reason,
			"remaining_moves": int(solver_res.get("minimum_moves", solution_arr.size())),
			"solver": solver_summary,
		}

	if solver_status == "UNSOLVABLE":
		return {
			"status": "NO_SOLUTION",
			"reason": "UNSOLVABLE",
			"has_hint": false,
			"hint_origin": "NONE",
			"witness_status": witness_status,
			"witness_reason": witness_reason,
			"solver": solver_summary,
		}

	if solver_status == "UNKNOWN":
		return {
			"status": "UNKNOWN",
			"reason": str(solver_res.get("reason", "")),
			"has_hint": false,
			"hint_origin": "NONE",
			"witness_status": witness_status,
			"witness_reason": witness_reason,
			"solver": solver_summary,
		}

	return {
		"status": "INVALID_INPUT",
		"reason": str(solver_res.get("reason", "INVALID_INPUT")),
		"has_hint": false,
		"hint_origin": "NONE",
		"witness_status": witness_status,
		"witness_reason": witness_reason,
		"solver": solver_summary,
	}


static func _match_and_verify_witness(snapshot: GameState, witness: Variant) -> Dictionary:
	var w_puzzle_id: String = ""
	var w_content_version: int = 0
	var w_rules_fp: String = ""
	var w_initial: GameState = null
	var w_moves: Array = []

	if witness is VerifiedWitness:
		var vw: VerifiedWitness = witness as VerifiedWitness
		w_puzzle_id = vw.get_puzzle_id()
		w_content_version = vw.get_content_version()
		w_rules_fp = vw.get_rules_fingerprint()
		w_initial = vw.get_initial_state_copy()
		w_moves = vw.get_moves_copy()
	elif witness is Dictionary:
		var raw: Dictionary = witness as Dictionary
		for key: String in ["puzzle_id", "content_version", "rules_fingerprint", "initial_state", "moves"]:
			if not raw.has(key):
				return _witness_rejected("INVALID_WITNESS")

		var pid_var: Variant = raw.get("puzzle_id")
		if not pid_var is String:
			return _witness_rejected("INVALID_WITNESS")
		w_puzzle_id = pid_var as String

		var cv_var: Variant = raw.get("content_version")
		if not _is_finite_int(cv_var):
			return _witness_rejected("INVALID_WITNESS")
		w_content_version = int(cv_var)

		var fp_var: Variant = raw.get("rules_fingerprint")
		if not fp_var is String:
			return _witness_rejected("INVALID_WITNESS")
		w_rules_fp = fp_var as String

		var init_res: Dictionary = _copy_initial_state_from_variant(
			raw.get("initial_state"),
			w_puzzle_id,
			w_content_version
		)
		if not bool(init_res.get("ok", false)):
			return _witness_rejected("INVALID_WITNESS")
		w_initial = init_res["state"] as GameState

		var moves_var: Variant = raw.get("moves")
		if not moves_var is Array or (moves_var as Array).is_empty():
			return _witness_rejected("INVALID_WITNESS")
		var parsed_moves: Dictionary = _parse_moves_array(moves_var as Array)
		if not bool(parsed_moves.get("ok", false)):
			return _witness_rejected("INVALID_WITNESS")
		w_moves = parsed_moves["moves"] as Array
	else:
		return _witness_rejected("INVALID_WITNESS")

	if w_puzzle_id.is_empty() or snapshot.puzzle_id.is_empty() or w_puzzle_id != snapshot.puzzle_id:
		return _witness_rejected("PUZZLE_ID_MISMATCH")
	if w_content_version < 1 or w_content_version != snapshot.content_version:
		return _witness_rejected("STALE_CONTENT_VERSION")

	var expected_fp: String = compute_rules_fingerprint(snapshot)
	if w_rules_fp.is_empty() or w_rules_fp != expected_fp:
		return _witness_rejected("STALE_RULES_FINGERPRINT")

	if w_initial == null or not _validate_state_structure(w_initial).is_empty():
		return _witness_rejected("INVALID_WITNESS")
	if w_initial.puzzle_id != w_puzzle_id:
		return _witness_rejected("PUZZLE_ID_MISMATCH")
	if w_initial.content_version != w_content_version:
		return _witness_rejected("STALE_CONTENT_VERSION")
	if (
		w_initial.capacity != snapshot.capacity
		or w_initial.tubes.size() != snapshot.tubes.size()
		or not _circuits_equal(w_initial.circuit, snapshot.circuit)
	):
		return _witness_rejected("RULES_MISMATCH")

	if w_moves.is_empty():
		return _witness_rejected("INVALID_WITNESS")

	if WinRules.is_won(w_initial):
		return _witness_rejected("NONWINNING_WITNESS")

	var sim: GameState = w_initial.copy()
	var matched_step: int = -1
	for step_index: int in range(w_moves.size()):
		if matched_step == -1 and _states_match_for_hint(sim, snapshot):
			matched_step = step_index
		var step: Array = w_moves[step_index] as Array
		var transition: Dictionary = MoveRules.pour(sim, int(step[0]), int(step[1]))
		if not bool(transition.get("ok", false)):
			return _witness_rejected("ILLEGAL_WITNESS_MOVE")
		var next_state: GameState = transition.get("state") as GameState
		if next_state == null:
			return _witness_rejected("ILLEGAL_WITNESS_MOVE")
		sim = next_state
		if step_index < w_moves.size() - 1 and WinRules.is_won(sim):
			return _witness_rejected("NONWINNING_WITNESS")

	if not WinRules.is_won(sim):
		return _witness_rejected("NONWINNING_WITNESS")

	if matched_step == -1:
		return {
			"matched": false,
			"witness_status": "DEVIATED",
			"witness_reason": "STATE_MISMATCH",
		}

	var snap_sim: GameState = snapshot.copy()
	if WinRules.is_won(snap_sim):
		return _witness_rejected("NONWINNING_WITNESS")
	for suffix_index: int in range(matched_step, w_moves.size()):
		var suffix_step: Array = w_moves[suffix_index] as Array
		var suffix_res: Dictionary = MoveRules.pour(snap_sim, int(suffix_step[0]), int(suffix_step[1]))
		if not bool(suffix_res.get("ok", false)):
			return _witness_rejected("ILLEGAL_WITNESS_MOVE")
		var suffix_next: GameState = suffix_res.get("state") as GameState
		if suffix_next == null:
			return _witness_rejected("ILLEGAL_WITNESS_MOVE")
		snap_sim = suffix_next
		if suffix_index < w_moves.size() - 1 and WinRules.is_won(snap_sim):
			return _witness_rejected("NONWINNING_WITNESS")

	if not WinRules.is_won(snap_sim):
		return _witness_rejected("NONWINNING_WITNESS")

	var first_move: Array = w_moves[matched_step] as Array
	return {
		"matched": true,
		"source_tube": int(first_move[0]),
		"destination_tube": int(first_move[1]),
		"matched_step": matched_step,
		"remaining_moves": w_moves.size() - matched_step,
	}


static func _witness_rejected(reason: String) -> Dictionary:
	return {
		"matched": false,
		"witness_status": "REJECTED",
		"witness_reason": reason,
	}


static func _copy_initial_state_from_variant(
	raw_state: Variant,
	fallback_puzzle_id: String,
	fallback_content_version: int
) -> Dictionary:
	if raw_state is GameState:
		var gs: GameState = (raw_state as GameState).copy()
		return {"ok": true, "state": gs}
	if not raw_state is Dictionary:
		return {"ok": false}
	var d: Dictionary = raw_state as Dictionary
	if not d.has("capacity") or not d.has("tubes"):
		return {"ok": false}
	var cap_var: Variant = d.get("capacity")
	if not _is_finite_int(cap_var):
		return {"ok": false}
	var tubes_var: Variant = d.get("tubes")
	if not tubes_var is Array:
		return {"ok": false}

	var circuit_dict: Dictionary = {}
	if d.has("circuit"):
		var circ_var: Variant = d.get("circuit")
		if not circ_var is Dictionary:
			return {"ok": false}
		circuit_dict = (circ_var as Dictionary).duplicate(true)

	var circuit_open_val: bool = false
	if d.has("circuit_open"):
		var co_var: Variant = d.get("circuit_open")
		if not co_var is bool:
			return {"ok": false}
		circuit_open_val = bool(co_var)
	if circuit_dict.is_empty() and circuit_open_val:
		return {"ok": false}

	var move_count_val: int = 0
	if d.has("move_count"):
		var mc_var: Variant = d.get("move_count")
		if not _is_finite_int(mc_var):
			return {"ok": false}
		move_count_val = int(mc_var)

	var gs: GameState = GameState.new()
	gs.level_id = fallback_puzzle_id
	gs.content_version = fallback_content_version
	gs.capacity = int(cap_var)
	gs.move_count = move_count_val
	gs.circuit = circuit_dict
	gs.circuit_open = circuit_open_val

	for raw_tube: Variant in (tubes_var as Array):
		if not raw_tube is Array:
			return {"ok": false}
		var typed_layers: Array[int] = []
		for colour_var: Variant in (raw_tube as Array):
			if not _is_finite_int(colour_var):
				return {"ok": false}
			typed_layers.append(int(colour_var))
		gs.tubes.append(TubeModel.new(typed_layers))

	return {"ok": true, "state": gs}


static func _parse_moves_array(moves: Array) -> Dictionary:
	var clean_moves: Array = []
	for step_var: Variant in moves:
		var parsed: Dictionary = _parse_move_pair(step_var)
		if not bool(parsed.get("ok", false)):
			return {"ok": false, "reason": "INVALID_MOVE_FORMAT"}
		var pair: Array[int] = [int(parsed["source"]), int(parsed["destination"])]
		clean_moves.append(pair)
	return {"ok": true, "moves": clean_moves}


static func _parse_move_pair(step_var: Variant) -> Dictionary:
	if not step_var is Array or (step_var as Array).size() != 2:
		return {"ok": false}
	var step: Array = step_var as Array
	if not _is_finite_int(step[0]) or not _is_finite_int(step[1]):
		return {"ok": false}
	return {"ok": true, "source": int(step[0]), "destination": int(step[1])}


static func _states_match_for_hint(a: GameState, b: GameState) -> bool:
	if a.capacity != b.capacity:
		return false
	if a.tubes.size() != b.tubes.size():
		return false
	if a.circuit_open != b.circuit_open:
		return false
	if not _circuits_equal(a.circuit, b.circuit):
		return false
	for index: int in range(a.tubes.size()):
		if a.tubes[index].layers != b.tubes[index].layers:
			return false
	return true


static func _circuits_equal(a: Dictionary, b: Dictionary) -> bool:
	if a.is_empty() and b.is_empty():
		return true
	if a.size() != b.size():
		return false
	for required_key: String in ["name", "version", "sensor_tube", "gate_tube", "target_colour"]:
		if not a.has(required_key) or not b.has(required_key):
			return false
	if str(a["name"]) != str(b["name"]):
		return false
	for int_key: String in ["version", "sensor_tube", "gate_tube", "target_colour"]:
		if not _is_finite_int(a[int_key]) or not _is_finite_int(b[int_key]):
			return false
		if int(a[int_key]) != int(b[int_key]):
			return false
	return true


static func _validate_hint_input(
	snapshot: GameState,
	max_states: int,
	timeout_ms: int,
	max_memory_bytes: int
) -> String:
	if snapshot == null:
		return "NULL_STATE"
	if max_states < 1:
		return "INVALID_STATE_BUDGET"
	if timeout_ms < 0:
		return "INVALID_TIMEOUT"
	if max_memory_bytes < 1:
		return "INVALID_MEMORY_BOUND"
	var struct_reason: String = _validate_state_structure(snapshot)
	if not struct_reason.is_empty():
		return struct_reason
	if snapshot.content_version < 1:
		return "INVALID_CONTENT_VERSION"
	return ""


static func _validate_state_structure(state: GameState) -> String:
	if state == null:
		return "NULL_STATE"
	if state.capacity < 1:
		return "INVALID_CAPACITY"
	if state.tubes.size() < 2:
		return "INVALID_TUBES"
	if state.move_count < 0:
		return "INVALID_MOVE_COUNT"

	var total_layers: int = 0
	for tube: TubeModel in state.tubes:
		if tube == null:
			return "INVALID_TUBE_STATE"
		if tube.layers.size() > state.capacity:
			return "INVALID_TUBE_STATE"
		total_layers += tube.layers.size()
		for colour: int in tube.layers:
			if colour < 0:
				return "INVALID_TUBE_STATE"
	if total_layers == 0:
		return "EMPTY_BOARD"

	if not state.circuit.is_empty():
		var circuit: Dictionary = state.circuit
		if circuit.size() != 5:
			return "INVALID_CIRCUIT"
		for required_key: String in ["name", "version", "sensor_tube", "gate_tube", "target_colour"]:
			if not circuit.has(required_key):
				return "INVALID_CIRCUIT"
		var name_val: Variant = circuit.get("name")
		if not name_val is String or (name_val as String) != "layer_circuit":
			return "INVALID_CIRCUIT"
		var version_val: Variant = circuit.get("version")
		if not _is_finite_int(version_val) or int(version_val) != 1:
			return "INVALID_CIRCUIT"
		var sensor_val: Variant = circuit.get("sensor_tube")
		var gate_val: Variant = circuit.get("gate_tube")
		var target_val: Variant = circuit.get("target_colour")
		if not _is_finite_int(sensor_val) or not _is_finite_int(gate_val) or not _is_finite_int(target_val):
			return "INVALID_CIRCUIT"
		var sensor_tube: int = int(sensor_val)
		var gate_tube: int = int(gate_val)
		var target_colour: int = int(target_val)
		if sensor_tube < 0 or sensor_tube >= state.tubes.size():
			return "INVALID_CIRCUIT"
		if gate_tube < 0 or gate_tube >= state.tubes.size():
			return "INVALID_CIRCUIT"
		if sensor_tube == gate_tube or target_colour < 0:
			return "INVALID_CIRCUIT"

	return ""


static func _build_solver_summary(solver_res: Dictionary) -> Dictionary:
	var summary: Dictionary = {
		"status": str(solver_res.get("status", "")),
		"expanded_states": int(solver_res.get("expanded_states", 0)),
		"visited_states": int(solver_res.get("visited_states", 0)),
		"elapsed_ms": int(solver_res.get("elapsed_ms", 0)),
		"estimated_bytes": int(solver_res.get("estimated_bytes", 0)),
	}
	if solver_res.has("reason"):
		summary["reason"] = str(solver_res.get("reason", ""))
	if solver_res.has("minimum_moves"):
		summary["minimum_moves"] = int(solver_res.get("minimum_moves", 0))
	return summary


static func _is_finite_int(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) == TYPE_FLOAT:
		var number: float = value
		return is_finite(number) and number == floor(number)
	return false
