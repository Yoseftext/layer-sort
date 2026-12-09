extends SceneTree

const PuzzleSolver = preload("res://scripts/domain/puzzle_solver.gd")
const PuzzleHint = preload("res://scripts/domain/puzzle_hint.gd")

var checks: int = 0
var failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _check(value: bool, label: String, diag: String = "") -> void:
	checks += 1
	if not value:
		failures += 1
		if diag.is_empty():
			push_error("PHASE2_HINT_FAIL " + label)
		else:
			push_error("PHASE2_HINT_FAIL %s | %s" % [label, diag])


func _fmt_hint(res: Dictionary) -> String:
	return "status=%s reason=%s has=%s origin=%s w_status=%s w_reason=%s move=%s rem=%s" % [
		str(res.get("status", "")),
		str(res.get("reason", "")),
		str(res.get("has_hint", false)),
		str(res.get("hint_origin", "")),
		str(res.get("witness_status", "")),
		str(res.get("witness_reason", "")),
		str(res.get("move", [])),
		str(res.get("remaining_moves", "")),
	]


func _move_equals(move_var: Variant, expected_src: int, expected_dst: int) -> bool:
	if not move_var is Array or (move_var as Array).size() != 2:
		return false
	var mv: Array = move_var as Array
	return int(mv[0]) == expected_src and int(mv[1]) == expected_dst


func _make_state(
	tube_layers: Array,
	capacity: int = 4,
	circuit: Dictionary = {},
	circuit_open: bool = false,
	move_count: int = 0,
	puzzle_id: String = "synthetic_hint_test",
	content_version: int = 1
) -> GameState:
	var state: GameState = GameState.new()
	state.level_id = puzzle_id
	state.content_version = content_version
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


func _serialize_state(state: GameState) -> Dictionary:
	var tubes_arr: Array = []
	for tube: TubeModel in state.tubes:
		var layer_arr: Array = []
		for colour: int in tube.layers:
			layer_arr.append(colour)
		tubes_arr.append(layer_arr)
	return {
		"capacity": state.capacity,
		"tubes": tubes_arr,
		"circuit": state.circuit.duplicate(true),
		"circuit_open": state.circuit_open,
	}


func _make_raw_witness(state: GameState, moves: Array, use_dict_state: bool = true) -> Dictionary:
	var copied_moves: Array = []
	for step_var: Variant in moves:
		var step: Array = step_var as Array
		copied_moves.append([int(step[0]), int(step[1])])
	return {
		"puzzle_id": state.puzzle_id,
		"content_version": state.content_version,
		"rules_fingerprint": PuzzleHint.compute_rules_fingerprint(state),
		"initial_state": _serialize_state(state) if use_dict_state else state.copy(),
		"moves": copied_moves,
	}


func _verify_hint_call_immutable(
	snapshot: GameState,
	witness: Variant,
	label: String,
	max_states: int = PuzzleSolver.DEFAULT_MAX_STATES,
	timeout_ms: int = PuzzleSolver.DEFAULT_TIMEOUT_MS,
	max_memory_bytes: int = PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES,
	allow_solver_fallback: bool = true
) -> Dictionary:
	var snap_id: String = snapshot.identity()
	var snap_circuit: Dictionary = snapshot.circuit.duplicate(true)
	var raw_json: String = ""
	if witness is Dictionary:
		raw_json = JSON.stringify(witness)

	var res: Dictionary = PuzzleHint.get_hint(
		snapshot,
		witness,
		max_states,
		timeout_ms,
		max_memory_bytes,
		allow_solver_fallback
	)
	var diag: String = _fmt_hint(res)
	_check(snapshot.identity() == snap_id, label + " snapshot identity immutable", diag)
	_check(snapshot.circuit == snap_circuit, label + " snapshot circuit immutable", diag)
	if witness is Dictionary:
		_check(JSON.stringify(witness) == raw_json, label + " raw witness dict immutable", diag)
	return res


func _verify_invalid_immutable(
	state: GameState,
	expected_reason: String,
	label: String,
	max_states: int = PuzzleSolver.DEFAULT_MAX_STATES,
	timeout_ms: int = PuzzleSolver.DEFAULT_TIMEOUT_MS,
	max_memory_bytes: int = PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES
) -> void:
	var before_id: String = state.identity()
	var before_circuit: Dictionary = state.circuit.duplicate(true)
	var res: Dictionary = PuzzleHint.get_hint(state, null, max_states, timeout_ms, max_memory_bytes)
	var diag: String = _fmt_hint(res)
	_check(
		res.get("status") == "INVALID_INPUT"
		and res.get("reason") == expected_reason
		and not bool(res.get("has_hint", true))
		and res.get("hint_origin") == "NONE"
		and res.get("witness_status") == "NONE"
		and res.get("witness_reason") == "",
		label,
		diag
	)
	_check(state.identity() == before_id, label + " immutable identity", diag)
	_check(state.circuit == before_circuit, label + " immutable circuit", diag)


func _test_initial_matching_witness_classic_and_circuit() -> void:
	for level_num: int in [1, 15]:
		var loaded: Dictionary = LevelLoader.read_file("res://content/levels/level_%03d.json" % level_num)
		_check(bool(loaded.get("ok", false)), "level_%03d loads" % level_num)
		var state: GameState = loaded.get("state") as GameState
		_check(state != null, "level_%03d state non-null" % level_num)
		if state == null:
			continue

		var solved: Dictionary = PuzzleSolver.solve(state)
		_check(solved.get("status") == "SOLVABLE", "level_%03d solvable" % level_num)
		var moves: Array = solved.get("solution", []) as Array
		_check(not moves.is_empty(), "level_%03d solution non-empty" % level_num)

		var built: Dictionary = PuzzleHint.build_witness(state, moves)
		_check(bool(built.get("ok", false)), "build_witness succeeds on level_%03d" % level_num, str(built.get("reason", "")))
		var witness: PuzzleHint.VerifiedWitness = built.get("witness") as PuzzleHint.VerifiedWitness
		_check(witness != null, "VerifiedWitness non-null on level_%03d" % level_num)
		if witness == null:
			continue

		_check(witness.get_puzzle_id() == state.puzzle_id, "witness puzzle_id matches level_%03d" % level_num)
		_check(witness.get_content_version() == state.content_version, "witness content_version matches level_%03d" % level_num)
		_check(
			witness.get_rules_fingerprint() == PuzzleHint.compute_rules_fingerprint(state),
			"witness fingerprint matches level_%03d" % level_num
		)
		_check(witness.get_move_count() == moves.size(), "witness move_count matches level_%03d" % level_num)

		var hint_vw: Dictionary = _verify_hint_call_immutable(state, witness, "initial VerifiedWitness level_%03d" % level_num)
		var expected_move: Array = moves[0] as Array
		_check(
			hint_vw.get("status") == "HINT_AVAILABLE"
			and bool(hint_vw.get("has_hint", false))
			and hint_vw.get("hint_origin") == "PRECOMPUTED_WITNESS"
			and hint_vw.get("witness_status") == "MATCHED"
			and hint_vw.get("witness_reason") == ""
			and int(hint_vw.get("matched_step", -1)) == 0
			and int(hint_vw.get("remaining_moves", -1)) == moves.size()
			and int(hint_vw.get("source_tube", -1)) == int(expected_move[0])
			and int(hint_vw.get("destination_tube", -1)) == int(expected_move[1])
			and _move_equals(hint_vw.get("move"), int(expected_move[0]), int(expected_move[1])),
			"initial hint matches witness step 0 on level_%03d" % level_num,
			_fmt_hint(hint_vw)
		)

		var raw_dict: Dictionary = _make_raw_witness(state, moves, true)
		var hint_raw: Dictionary = _verify_hint_call_immutable(state, raw_dict, "initial raw witness level_%03d" % level_num)
		_check(
			hint_raw.get("status") == "HINT_AVAILABLE"
			and hint_raw.get("hint_origin") == "PRECOMPUTED_WITNESS"
			and hint_raw.get("witness_status") == "MATCHED"
			and int(hint_raw.get("matched_step", -1)) == 0
			and _move_equals(hint_raw.get("move"), int(expected_move[0]), int(expected_move[1])),
			"initial hint matches raw dict witness on level_%03d" % level_num,
			_fmt_hint(hint_raw)
		)

	# Fingerprint stability across dynamic move_count and circuit_open.
	var state_15: GameState = LevelLoader.read_file("res://content/levels/level_015.json").get("state") as GameState
	var shifted_15: GameState = state_15.copy()
	shifted_15.move_count = 12
	shifted_15.circuit_open = true
	_check(
		PuzzleHint.compute_rules_fingerprint(state_15) == PuzzleHint.compute_rules_fingerprint(shifted_15),
		"compute_rules_fingerprint excludes move_count and circuit_open"
	)


func _test_advanced_session_matching_and_no_autoplay() -> void:
	for level_num: int in [1, 15]:
		var state: GameState = LevelLoader.read_file("res://content/levels/level_%03d.json" % level_num).get("state") as GameState
		var moves: Array = PuzzleSolver.solve(state).get("solution", []) as Array
		var witness: PuzzleHint.VerifiedWitness = PuzzleHint.build_witness(state, moves).get("witness") as PuzzleHint.VerifiedWitness

		var session: GameSession = GameSession.new(state)
		var advance_steps: int = mini(3, moves.size() - 1)
		for step_idx: int in range(advance_steps):
			var mv: Array = moves[step_idx] as Array
			var sub: Dictionary = session.submit(int(mv[0]), int(mv[1]))
			_check(bool(sub.get("ok", false)), "session advance step %d level_%03d" % [step_idx, level_num])
			session.finish_animation()

		var snap: GameState = session.snapshot()
		var snap_id_before: String = snap.identity()
		var hist_before: int = session.history_size()
		var locked_before: bool = session.animation_locked

		var hint: Dictionary = _verify_hint_call_immutable(snap, witness, "advanced session level_%03d" % level_num)
		var next_mv: Array = moves[advance_steps] as Array
		_check(
			hint.get("status") == "HINT_AVAILABLE"
			and bool(hint.get("has_hint", false))
			and hint.get("hint_origin") == "PRECOMPUTED_WITNESS"
			and hint.get("witness_status") == "MATCHED"
			and int(hint.get("matched_step", -1)) == advance_steps
			and int(hint.get("remaining_moves", -1)) == moves.size() - advance_steps
			and int(hint.get("source_tube", -1)) == int(next_mv[0])
			and int(hint.get("destination_tube", -1)) == int(next_mv[1]),
			"advanced GameSession snapshot matches witness step %d on level_%03d" % [advance_steps, level_num],
			_fmt_hint(hint)
		)
		_check(
			session.snapshot().identity() == snap_id_before
			and session.history_size() == hist_before
			and session.animation_locked == locked_before,
			"get_hint does not auto-play or mutate GameSession on level_%03d" % level_num
		)


func _test_deviation_fallback_and_dead_end() -> void:
	# Deviation on Classic level_001: first witness move is [0, 3], pour [0, 4] instead.
	var state_1: GameState = LevelLoader.read_file("res://content/levels/level_001.json").get("state") as GameState
	var moves_1: Array = PuzzleSolver.solve(state_1).get("solution", []) as Array
	var witness_1: PuzzleHint.VerifiedWitness = PuzzleHint.build_witness(state_1, moves_1).get("witness") as PuzzleHint.VerifiedWitness

	var session_dev: GameSession = GameSession.new(state_1)
	var first_mv: Array = moves_1[0] as Array
	var alt_dst: int = 4 if int(first_mv[1]) != 4 else 3
	var dev_submit: Dictionary = session_dev.submit(int(first_mv[0]), alt_dst)
	_check(bool(dev_submit.get("ok", false)), "deviating move succeeds on level_001")
	session_dev.finish_animation()
	var dev_snap: GameState = session_dev.snapshot()
	var dev_hist: int = session_dev.history_size()

	var fallback_hint: Dictionary = _verify_hint_call_immutable(dev_snap, witness_1, "deviation fallback level_001")
	_check(
		fallback_hint.get("status") == "HINT_AVAILABLE"
		and bool(fallback_hint.get("has_hint", false))
		and fallback_hint.get("hint_origin") == "BOUNDED_SOLVER"
		and fallback_hint.get("witness_status") == "DEVIATED"
		and fallback_hint.get("witness_reason") == "STATE_MISMATCH"
		and fallback_hint.has("solver"),
		"deviation falls back to PuzzleSolver on level_001",
		_fmt_hint(fallback_hint)
	)
	if bool(fallback_hint.get("has_hint", false)):
		var after_hint_res: Dictionary = MoveRules.pour(
			dev_snap,
			int(fallback_hint.get("source_tube", -1)),
			int(fallback_hint.get("destination_tube", -1))
		)
		_check(bool(after_hint_res.get("ok", false)), "fallback move is legal on deviated state")
		var cont_solve: Dictionary = PuzzleSolver.solve(after_hint_res.get("state") as GameState)
		_check(cont_solve.get("status") == "SOLVABLE", "fallback move preserves solvability")
	_check(
		session_dev.snapshot().identity() == dev_snap.identity() and session_dev.history_size() == dev_hist,
		"deviation fallback preserves GameSession"
	)

	var no_fallback: Dictionary = _verify_hint_call_immutable(
		dev_snap,
		witness_1,
		"deviation allow_solver_fallback=false",
		PuzzleSolver.DEFAULT_MAX_STATES,
		PuzzleSolver.DEFAULT_TIMEOUT_MS,
		PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES,
		false
	)
	_check(
		no_fallback.get("status") == "UNKNOWN"
		and no_fallback.get("reason") == "NO_VERIFIED_WITNESS"
		and not bool(no_fallback.get("has_hint", true))
		and no_fallback.get("hint_origin") == "NONE"
		and no_fallback.get("witness_status") == "DEVIATED"
		and no_fallback.get("witness_reason") == "STATE_MISMATCH",
		"allow_solver_fallback=false returns UNKNOWN NO_VERIFIED_WITNESS on deviation",
		_fmt_hint(no_fallback)
	)

	# Deviation into dead end: solvable board where [0, 1] enters an UNSOLVABLE 3-state cycle.
	var branch_board: GameState = _make_state([[0, 1], [0, 2, 1], [2, 2, 2], [1, 0, 1, 0]], 4, {}, false, 0, "branch_dead_end", 1)
	var branch_sol: Array = PuzzleSolver.solve(branch_board).get("solution", []) as Array
	var branch_witness: PuzzleHint.VerifiedWitness = PuzzleHint.build_witness(branch_board, branch_sol).get("witness") as PuzzleHint.VerifiedWitness
	_check(branch_witness != null, "branch_dead_end witness builds")

	var dead_session: GameSession = GameSession.new(branch_board)
	_check(bool(dead_session.submit(0, 1).get("ok", false)), "dead-end move [0, 1] is legal")
	dead_session.finish_animation()
	var dead_snap: GameState = dead_session.snapshot()
	var dead_res: Dictionary = _verify_hint_call_immutable(dead_snap, branch_witness, "deviation into dead end")
	_check(
		dead_res.get("status") == "NO_SOLUTION"
		and dead_res.get("reason") == "UNSOLVABLE"
		and not bool(dead_res.get("has_hint", true))
		and dead_res.get("hint_origin") == "NONE"
		and dead_res.get("witness_status") == "DEVIATED"
		and dead_res.get("witness_reason") == "STATE_MISMATCH",
		"deviation into dead end returns NO_SOLUTION",
		_fmt_hint(dead_res)
	)


func _test_circuit_latch_and_role_identity() -> void:
	var state_15: GameState = LevelLoader.read_file("res://content/levels/level_015.json").get("state") as GameState
	var moves_15: Array = PuzzleSolver.solve(state_15).get("solution", []) as Array
	var witness_15: PuzzleHint.VerifiedWitness = PuzzleHint.build_witness(state_15, moves_15).get("witness") as PuzzleHint.VerifiedWitness

	# Flipped latch at step 0 (circuit_open true instead of false) must NOT match witness.
	var flipped_open_0: GameState = state_15.copy()
	flipped_open_0.circuit_open = true
	var res_flip_0: Dictionary = _verify_hint_call_immutable(
		flipped_open_0,
		witness_15,
		"flipped latch at step 0",
		PuzzleSolver.DEFAULT_MAX_STATES,
		PuzzleSolver.DEFAULT_TIMEOUT_MS,
		PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES,
		false
	)
	_check(
		res_flip_0.get("status") == "UNKNOWN"
		and res_flip_0.get("witness_status") == "DEVIATED"
		and res_flip_0.get("witness_reason") == "STATE_MISMATCH",
		"flipped circuit_open=true at step 0 rejected from witness match",
		_fmt_hint(res_flip_0)
	)

	# Advance 1 move on level_015 so latch opens naturally, verify match, then flip closed and verify rejection.
	var step1_res: Dictionary = MoveRules.pour(state_15, int((moves_15[0] as Array)[0]), int((moves_15[0] as Array)[1]))
	var open_step1: GameState = step1_res.get("state") as GameState
	_check(open_step1.circuit_open, "level_015 move 0 opens circuit latch")

	var res_open_1: Dictionary = _verify_hint_call_immutable(open_step1, witness_15, "open latch step 1 match")
	_check(
		res_open_1.get("status") == "HINT_AVAILABLE"
		and res_open_1.get("hint_origin") == "PRECOMPUTED_WITNESS"
		and res_open_1.get("witness_status") == "MATCHED"
		and int(res_open_1.get("matched_step", -1)) == 1,
		"open circuit latch matches witness step 1",
		_fmt_hint(res_open_1)
	)

	var flipped_closed_1: GameState = open_step1.copy()
	flipped_closed_1.circuit_open = false
	var res_flip_1: Dictionary = _verify_hint_call_immutable(
		flipped_closed_1,
		witness_15,
		"flipped latch at step 1",
		PuzzleSolver.DEFAULT_MAX_STATES,
		PuzzleSolver.DEFAULT_TIMEOUT_MS,
		PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES,
		false
	)
	_check(
		res_flip_1.get("status") == "UNKNOWN"
		and res_flip_1.get("witness_status") == "DEVIATED"
		and res_flip_1.get("witness_reason") == "STATE_MISMATCH",
		"flipped circuit_open=false at step 1 rejected from witness match",
		_fmt_hint(res_flip_1)
	)

	# Circuit role identity: identical tubes, changed sensor_tube / gate_tube / target_colour.
	var role_tubes: Array = [[0, 0, 0, 0], [1, 1, 1, 1], [2, 2, 2, 2], []]
	var role_a: GameState = _make_state(role_tubes, 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 2,
	}, false, 0, "role_identity_test", 1)
	var moves_a: Array = PuzzleSolver.solve(role_a).get("solution", []) as Array
	var witness_a: PuzzleHint.VerifiedWitness = PuzzleHint.build_witness(role_a, moves_a).get("witness") as PuzzleHint.VerifiedWitness

	var role_swapped: GameState = _make_state(role_tubes, 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 1,
		"gate_tube": 0,
		"target_colour": 2,
	}, false, 0, "role_identity_test", 1)
	_check(
		PuzzleHint.compute_rules_fingerprint(role_swapped) != PuzzleHint.compute_rules_fingerprint(role_a),
		"swapped sensor/gate changes rules fingerprint"
	)
	var hint_swapped: Dictionary = _verify_hint_call_immutable(role_swapped, witness_a, "swapped sensor/gate roles")
	_check(
		hint_swapped.get("status") == "HINT_AVAILABLE"
		and hint_swapped.get("hint_origin") == "BOUNDED_SOLVER"
		and hint_swapped.get("witness_status") == "REJECTED"
		and hint_swapped.get("witness_reason") == "STALE_RULES_FINGERPRINT"
		and int(hint_swapped.get("source_tube", -1)) == 1
		and int(hint_swapped.get("destination_tube", -1)) == 3
		and int(hint_swapped.get("remaining_moves", -1)) == 2,
		"swapped sensor/gate rejects witness via STALE_RULES_FINGERPRINT and solver respects actual roles",
		_fmt_hint(hint_swapped)
	)

	var role_target: GameState = _make_state(role_tubes, 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 1,
	}, false, 0, "role_identity_test", 1)
	_check(
		PuzzleHint.compute_rules_fingerprint(role_target) != PuzzleHint.compute_rules_fingerprint(role_a),
		"changed target_colour changes rules fingerprint"
	)
	var hint_target: Dictionary = _verify_hint_call_immutable(role_target, witness_a, "changed target_colour")
	_check(
		hint_target.get("witness_status") == "REJECTED"
		and hint_target.get("witness_reason") == "STALE_RULES_FINGERPRINT",
		"changed target_colour rejects witness via STALE_RULES_FINGERPRINT",
		_fmt_hint(hint_target)
	)

	var role_locked: GameState = _make_state(role_tubes, 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 2,
		"target_colour": 2,
	}, false, 0, "role_identity_test", 1)
	var hint_locked: Dictionary = _verify_hint_call_immutable(role_locked, witness_a, "gate_tube=2 locked")
	_check(
		hint_locked.get("status") == "NO_SOLUTION"
		and hint_locked.get("reason") == "UNSOLVABLE"
		and hint_locked.get("witness_status") == "REJECTED"
		and hint_locked.get("witness_reason") == "STALE_RULES_FINGERPRINT",
		"gate_tube holding target colour rejects witness and returns NO_SOLUTION",
		_fmt_hint(hint_locked)
	)


func _test_stale_mismatch_and_mutation_isolation() -> void:
	var state_1: GameState = LevelLoader.read_file("res://content/levels/level_001.json").get("state") as GameState
	var moves_1: Array = PuzzleSolver.solve(state_1).get("solution", []) as Array
	var witness_1: PuzzleHint.VerifiedWitness = PuzzleHint.build_witness(state_1, moves_1).get("witness") as PuzzleHint.VerifiedWitness

	var stale_cv_state: GameState = state_1.copy()
	stale_cv_state.content_version = 2
	var res_cv: Dictionary = _verify_hint_call_immutable(stale_cv_state, witness_1, "stale content_version")
	_check(
		res_cv.get("status") == "HINT_AVAILABLE"
		and res_cv.get("hint_origin") == "BOUNDED_SOLVER"
		and res_cv.get("witness_status") == "REJECTED"
		and res_cv.get("witness_reason") == "STALE_CONTENT_VERSION",
		"stale content_version rejected via STALE_CONTENT_VERSION",
		_fmt_hint(res_cv)
	)

	var other_id_state: GameState = state_1.copy()
	other_id_state.level_id = "level_999"
	var res_id: Dictionary = _verify_hint_call_immutable(other_id_state, witness_1, "puzzle_id mismatch")
	_check(
		res_id.get("status") == "HINT_AVAILABLE"
		and res_id.get("hint_origin") == "BOUNDED_SOLVER"
		and res_id.get("witness_status") == "REJECTED"
		and res_id.get("witness_reason") == "PUZZLE_ID_MISMATCH",
		"puzzle_id mismatch rejected via PUZZLE_ID_MISMATCH",
		_fmt_hint(res_id)
	)

	var raw_stale_fp: Dictionary = _make_raw_witness(state_1, moves_1, true)
	raw_stale_fp["rules_fingerprint"] = "stale_rules_v0"
	var res_fp: Dictionary = _verify_hint_call_immutable(state_1, raw_stale_fp, "stale rules_fingerprint")
	_check(
		res_fp.get("witness_status") == "REJECTED"
		and res_fp.get("witness_reason") == "STALE_RULES_FINGERPRINT",
		"stale rules_fingerprint rejected via STALE_RULES_FINGERPRINT",
		_fmt_hint(res_fp)
	)

	# Forged raw witness claiming matching fingerprint but mismatched initial_state tube count.
	var forged_state: GameState = _make_state([[0, 0, 1, 1], [1, 1, 0, 0], []], 4, {}, false, 0, state_1.puzzle_id, state_1.content_version)
	var raw_forged: Dictionary = _make_raw_witness(forged_state, [[0, 2], [1, 2], [0, 1]], true)
	raw_forged["rules_fingerprint"] = PuzzleHint.compute_rules_fingerprint(state_1)
	var res_forged: Dictionary = _verify_hint_call_immutable(state_1, raw_forged, "forged rules_mismatch")
	_check(
		res_forged.get("witness_status") == "REJECTED"
		and res_forged.get("witness_reason") == "RULES_MISMATCH",
		"forged initial_state mismatch rejected via RULES_MISMATCH",
		_fmt_hint(res_forged)
	)

	# Raw Dictionary witness supplying GameState initial_state with mismatched level_id / content_version.
	var raw_gs_bad_id: Dictionary = _make_raw_witness(state_1, moves_1, false)
	(raw_gs_bad_id["initial_state"] as GameState).level_id = "other_level"
	var res_gs_bad_id: Dictionary = _verify_hint_call_immutable(state_1, raw_gs_bad_id, "raw GameState initial_state level_id mismatch")
	_check(
		res_gs_bad_id.get("witness_status") == "REJECTED"
		and res_gs_bad_id.get("witness_reason") == "PUZZLE_ID_MISMATCH",
		"raw witness GameState initial_state level_id mismatch rejected via PUZZLE_ID_MISMATCH",
		_fmt_hint(res_gs_bad_id)
	)

	var raw_gs_bad_cv: Dictionary = _make_raw_witness(state_1, moves_1, false)
	(raw_gs_bad_cv["initial_state"] as GameState).content_version = 99
	var res_gs_bad_cv: Dictionary = _verify_hint_call_immutable(state_1, raw_gs_bad_cv, "raw GameState initial_state content_version mismatch")
	_check(
		res_gs_bad_cv.get("witness_status") == "REJECTED"
		and res_gs_bad_cv.get("witness_reason") == "STALE_CONTENT_VERSION",
		"raw witness GameState initial_state content_version mismatch rejected via STALE_CONTENT_VERSION",
		_fmt_hint(res_gs_bad_cv)
	)

	# Non-dict / non-witness type rejected cleanly.
	var res_bad_type: Dictionary = _verify_hint_call_immutable(state_1, "not_a_witness", "bad witness type")
	_check(
		res_bad_type.get("witness_status") == "REJECTED"
		and res_bad_type.get("witness_reason") == "INVALID_WITNESS",
		"invalid witness type rejected via INVALID_WITNESS",
		_fmt_hint(res_bad_type)
	)

	# Post-build mutation isolation on VerifiedWitness.
	var src_state: GameState = state_1.copy()
	var src_moves: Array = []
	for mv: Variant in moves_1:
		var pair: Array = mv as Array
		src_moves.append([int(pair[0]), int(pair[1])])
	var isolated_vw: PuzzleHint.VerifiedWitness = PuzzleHint.build_witness(src_state, src_moves).get("witness") as PuzzleHint.VerifiedWitness

	src_state.level_id = "mutated"
	src_state.content_version = 99
	src_state.tubes[0].layers.clear()
	(src_moves[0] as Array)[0] = 99
	src_moves.clear()

	var leaked_moves: Array = isolated_vw.get_moves_copy()
	(leaked_moves[0] as Array)[0] = 88
	leaked_moves.clear()
	var leaked_init: GameState = isolated_vw.get_initial_state_copy()
	leaked_init.tubes[0].layers.clear()

	_check(isolated_vw.get_puzzle_id() == "level_001", "VerifiedWitness puzzle_id isolated")
	_check(isolated_vw.get_content_version() == 1, "VerifiedWitness content_version isolated")
	_check(isolated_vw.get_move_count() == moves_1.size(), "VerifiedWitness move_count isolated")
	var isolated_hint: Dictionary = _verify_hint_call_immutable(state_1, isolated_vw, "mutation-isolated VerifiedWitness")
	_check(
		isolated_hint.get("status") == "HINT_AVAILABLE"
		and isolated_hint.get("hint_origin") == "PRECOMPUTED_WITNESS"
		and isolated_hint.get("witness_status") == "MATCHED",
		"VerifiedWitness still matches after caller and getter mutations",
		_fmt_hint(isolated_hint)
	)


func _test_legal_but_nonwinning_witnesses_and_dead_end_board() -> void:
	var branch_board: GameState = _make_state([[0, 1], [0, 2, 1], [2, 2, 2], [1, 0, 1, 0]], 4, {}, false, 0, "branch_dead_end", 1)

	# 1. Legal move [0, 1] enters dead end: must be rejected by build_witness AND get_hint.
	var bw_dead: Dictionary = PuzzleHint.build_witness(branch_board, [[0, 1]])
	_check(
		not bool(bw_dead.get("ok", true)) and bw_dead.get("reason") == "NONWINNING_WITNESS",
		"build_witness rejects legal dead-end move",
		str(bw_dead)
	)
	var raw_dead: Dictionary = _make_raw_witness(branch_board, [[0, 1]], true)
	var hint_dead_raw: Dictionary = _verify_hint_call_immutable(branch_board, raw_dead, "raw dead-end witness on solvable board")
	_check(
		hint_dead_raw.get("status") == "HINT_AVAILABLE"
		and hint_dead_raw.get("hint_origin") == "BOUNDED_SOLVER"
		and hint_dead_raw.get("witness_status") == "REJECTED"
		and hint_dead_raw.get("witness_reason") == "NONWINNING_WITNESS"
		and not _move_equals(hint_dead_raw.get("move"), 0, 1),
		"raw dead-end witness rejected and never returned as hint",
		_fmt_hint(hint_dead_raw)
	)

	# 2. Truncated sequence on level_001.
	var state_1: GameState = LevelLoader.read_file("res://content/levels/level_001.json").get("state") as GameState
	var moves_1: Array = PuzzleSolver.solve(state_1).get("solution", []) as Array
	var truncated: Array = moves_1.slice(0, moves_1.size() - 1)
	var bw_trunc: Dictionary = PuzzleHint.build_witness(state_1, truncated)
	_check(
		not bool(bw_trunc.get("ok", true)) and bw_trunc.get("reason") == "NONWINNING_WITNESS",
		"build_witness rejects truncated sequence",
		str(bw_trunc)
	)
	var raw_trunc: Dictionary = _make_raw_witness(state_1, truncated, true)
	var hint_trunc: Dictionary = _verify_hint_call_immutable(
		state_1,
		raw_trunc,
		"truncated raw witness",
		PuzzleSolver.DEFAULT_MAX_STATES,
		PuzzleSolver.DEFAULT_TIMEOUT_MS,
		PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES,
		false
	)
	_check(
		hint_trunc.get("status") == "UNKNOWN"
		and hint_trunc.get("witness_status") == "REJECTED"
		and hint_trunc.get("witness_reason") == "NONWINNING_WITNESS"
		and not bool(hint_trunc.get("has_hint", true)),
		"truncated raw witness rejected in get_hint",
		_fmt_hint(hint_trunc)
	)

	# 3. Legal moves not reaching win (back-and-forth pour into empty tubes).
	var nonwinning_moves: Array = [[0, 3], [3, 4]]
	var bw_nonwin: Dictionary = PuzzleHint.build_witness(state_1, nonwinning_moves)
	_check(
		not bool(bw_nonwin.get("ok", true)) and bw_nonwin.get("reason") == "NONWINNING_WITNESS",
		"build_witness rejects legal non-winning moves"
	)
	var raw_nonwin: Dictionary = _make_raw_witness(state_1, nonwinning_moves, true)
	var hint_nonwin: Dictionary = _verify_hint_call_immutable(
		state_1,
		raw_nonwin,
		"legal non-winning moves raw witness",
		PuzzleSolver.DEFAULT_MAX_STATES,
		PuzzleSolver.DEFAULT_TIMEOUT_MS,
		PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES,
		false
	)
	_check(
		hint_nonwin.get("witness_status") == "REJECTED"
		and hint_nonwin.get("witness_reason") == "NONWINNING_WITNESS"
		and not bool(hint_nonwin.get("has_hint", true)),
		"legal non-winning raw witness rejected in get_hint",
		_fmt_hint(hint_nonwin)
	)

	# 4. Illegal move in raw witness.
	var illegal_raw: Dictionary = _make_raw_witness(state_1, [[0, 1]], true)
	var hint_illegal: Dictionary = _verify_hint_call_immutable(state_1, illegal_raw, "illegal move raw witness")
	_check(
		hint_illegal.get("witness_status") == "REJECTED"
		and hint_illegal.get("witness_reason") == "ILLEGAL_WITNESS_MOVE",
		"illegal witness move rejected via ILLEGAL_WITNESS_MOVE",
		_fmt_hint(hint_illegal)
	)

	# 5. Dead-end board WITH legal moves: must reject witness and return NO_SOLUTION.
	var dead_with_moves: GameState = _make_state(
		[[0, 1, 2, 0], [0, 1, 2, 0], [1, 2, 1, 2], []],
		4,
		{},
		false,
		0,
		"dead_with_legal_moves",
		1
	)
	var raw_on_dead: Dictionary = _make_raw_witness(dead_with_moves, [[0, 3]], true)
	var res_dead_moves: Dictionary = _verify_hint_call_immutable(dead_with_moves, raw_on_dead, "dead-end board with legal moves")
	_check(
		res_dead_moves.get("status") == "NO_SOLUTION"
		and res_dead_moves.get("reason") == "UNSOLVABLE"
		and not bool(res_dead_moves.get("has_hint", true))
		and res_dead_moves.get("hint_origin") == "NONE"
		and res_dead_moves.get("witness_status") == "REJECTED"
		and res_dead_moves.get("witness_reason") == "NONWINNING_WITNESS",
		"dead-end board with legal moves returns NO_SOLUTION and rejects non-winning witness",
		_fmt_hint(res_dead_moves)
	)


func _test_already_won() -> void:
	var classic_won: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1], []], 4, {}, false, 0, "won_classic", 1)
	var res_classic: Dictionary = _verify_hint_call_immutable(classic_won, null, "already won classic")
	_check(
		res_classic.get("status") == "ALREADY_WON"
		and res_classic.get("reason") == "ALREADY_WON"
		and not bool(res_classic.get("has_hint", true))
		and res_classic.get("hint_origin") == "NONE"
		and res_classic.get("witness_status") == "NONE"
		and res_classic.get("witness_reason") == "",
		"already-won classic returns ALREADY_WON",
		_fmt_hint(res_classic)
	)

	var circuit_won: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 0,
	}, true, 0, "won_circuit", 1)
	var res_circuit: Dictionary = _verify_hint_call_immutable(circuit_won, null, "already won circuit")
	_check(
		res_circuit.get("status") == "ALREADY_WON"
		and res_circuit.get("reason") == "ALREADY_WON"
		and not bool(res_circuit.get("has_hint", true))
		and res_circuit.get("hint_origin") == "NONE",
		"already-won open circuit returns ALREADY_WON",
		_fmt_hint(res_circuit)
	)


func _test_bounds_and_unsolvable() -> void:
	var state_15: GameState = LevelLoader.read_file("res://content/levels/level_015.json").get("state") as GameState
	var state_19: GameState = LevelLoader.read_file("res://content/levels/level_019.json").get("state") as GameState

	var res_timeout: Dictionary = _verify_hint_call_immutable(
		state_15,
		null,
		"timeout_ms=0",
		PuzzleSolver.DEFAULT_MAX_STATES,
		0,
		PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES
	)
	_check(
		res_timeout.get("status") == "UNKNOWN"
		and res_timeout.get("reason") == "TIMEOUT"
		and not bool(res_timeout.get("has_hint", true))
		and res_timeout.get("hint_origin") == "NONE",
		"timeout_ms=0 returns UNKNOWN TIMEOUT",
		_fmt_hint(res_timeout)
	)

	var res_state_budget: Dictionary = _verify_hint_call_immutable(
		state_19,
		null,
		"max_states=1",
		1,
		PuzzleSolver.DEFAULT_TIMEOUT_MS,
		PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES
	)
	_check(
		res_state_budget.get("status") == "UNKNOWN"
		and res_state_budget.get("reason") == "STATE_BUDGET"
		and not bool(res_state_budget.get("has_hint", true))
		and res_state_budget.get("hint_origin") == "NONE",
		"max_states=1 returns UNKNOWN STATE_BUDGET",
		_fmt_hint(res_state_budget)
	)

	var res_memory_budget: Dictionary = _verify_hint_call_immutable(
		state_19,
		null,
		"max_memory_bytes=1",
		PuzzleSolver.DEFAULT_MAX_STATES,
		PuzzleSolver.DEFAULT_TIMEOUT_MS,
		1
	)
	_check(
		res_memory_budget.get("status") == "UNKNOWN"
		and res_memory_budget.get("reason") == "MEMORY_BUDGET"
		and not bool(res_memory_budget.get("has_hint", true))
		and res_memory_budget.get("hint_origin") == "NONE",
		"max_memory_bytes=1 returns UNKNOWN MEMORY_BUDGET",
		_fmt_hint(res_memory_budget)
	)

	var unsolv_classic: GameState = _make_state([[0, 1, 2, 0], [0, 1, 2, 0], [1, 2, 1, 2], []], 4)
	var res_unsolv_classic: Dictionary = _verify_hint_call_immutable(unsolv_classic, null, "unsolvable classic")
	_check(
		res_unsolv_classic.get("status") == "NO_SOLUTION"
		and res_unsolv_classic.get("reason") == "UNSOLVABLE"
		and not bool(res_unsolv_classic.get("has_hint", true))
		and res_unsolv_classic.get("hint_origin") == "NONE",
		"unsolvable classic returns NO_SOLUTION",
		_fmt_hint(res_unsolv_classic)
	)

	var unsolv_circuit: GameState = _make_state([[0, 0, 0, 0], [1, 1, 1, 1], [], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 1,
	})
	var res_unsolv_circuit: Dictionary = _verify_hint_call_immutable(unsolv_circuit, null, "unsolvable circuit")
	_check(
		res_unsolv_circuit.get("status") == "NO_SOLUTION"
		and res_unsolv_circuit.get("reason") == "UNSOLVABLE"
		and not bool(res_unsolv_circuit.get("has_hint", true))
		and res_unsolv_circuit.get("hint_origin") == "NONE",
		"unsolvable circuit returns NO_SOLUTION",
		_fmt_hint(res_unsolv_circuit)
	)


func _test_invalid_inputs() -> void:
	var null_res: Dictionary = PuzzleHint.get_hint(null)
	_check(
		null_res.get("status") == "INVALID_INPUT"
		and null_res.get("reason") == "NULL_STATE"
		and not bool(null_res.get("has_hint", true))
		and null_res.get("hint_origin") == "NONE",
		"rejects null snapshot",
		_fmt_hint(null_res)
	)
	_check(PuzzleHint.compute_rules_fingerprint(null) == "", "compute_rules_fingerprint returns empty on null")

	var valid: GameState = _make_state([[0, 0, 1, 1], [1, 1, 0, 0], []], 4)
	_verify_invalid_immutable(valid, "INVALID_STATE_BUDGET", "rejects max_states < 1", 0, 5000, 1024)
	_verify_invalid_immutable(valid, "INVALID_TIMEOUT", "rejects timeout_ms < 0", 100, -1, 1024)
	_verify_invalid_immutable(valid, "INVALID_MEMORY_BOUND", "rejects max_memory_bytes < 1", 100, 5000, 0)

	_verify_invalid_immutable(_make_state([[0], [0]], 0), "INVALID_CAPACITY", "rejects capacity < 1")
	_verify_invalid_immutable(_make_state([[0, 0]], 4), "INVALID_TUBES", "rejects < 2 tubes")
	_verify_invalid_immutable(_make_state([[0, 0, 1, 1], [1, 1, 0, 0], []], 4, {}, false, -1), "INVALID_MOVE_COUNT", "rejects negative move_count")
	_verify_invalid_immutable(_make_state([[0, 0, 1, 1], [1, 1, 0, 0], []], 4, {}, false, 0, "bad_cv", 0), "INVALID_CONTENT_VERSION", "rejects content_version < 1")
	_verify_invalid_immutable(_make_state([[], [], []], 4), "EMPTY_BOARD", "rejects empty board")
	_verify_invalid_immutable(_make_state([[0, 0, 0, 0, 0], []], 4), "INVALID_TUBE_STATE", "rejects tube overflow")
	_verify_invalid_immutable(_make_state([[0, -1], []], 4), "INVALID_TUBE_STATE", "rejects negative colour")

	var null_tube: GameState = _make_state([[0, 0], []], 4)
	null_tube.tubes[1] = null
	var null_tube_res: Dictionary = PuzzleHint.get_hint(null_tube)
	_check(
		null_tube_res.get("status") == "INVALID_INPUT" and null_tube_res.get("reason") == "INVALID_TUBE_STATE",
		"rejects null tube",
		_fmt_hint(null_tube_res)
	)
	_check(PuzzleHint.compute_rules_fingerprint(null_tube) == "", "compute_rules_fingerprint returns empty on null tube")

	var bad_circuit_same: GameState = _make_state([[0, 1], [1, 0], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 1,
		"gate_tube": 1,
		"target_colour": 0,
	})
	_verify_invalid_immutable(bad_circuit_same, "INVALID_CIRCUIT", "rejects sensor_tube == gate_tube")
	_check(PuzzleHint.compute_rules_fingerprint(bad_circuit_same) == "", "compute_rules_fingerprint returns empty on bad circuit")

	_verify_invalid_immutable(_make_state([[0, 1], [1, 0], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 1,
		"target_colour": 0,
		"extra": 1,
	}), "INVALID_CIRCUIT", "rejects circuit with extra keys")

	_verify_invalid_immutable(_make_state([[0, 1], [1, 0], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0,
		"gate_tube": 5,
		"target_colour": 0,
	}), "INVALID_CIRCUIT", "rejects out-of-range gate_tube")

	_verify_invalid_immutable(_make_state([[0, 1], [1, 0], []], 4, {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": 0.5,
		"gate_tube": 1,
		"target_colour": 0,
	}), "INVALID_CIRCUIT", "rejects fractional sensor_tube")


func _run() -> void:
	_test_initial_matching_witness_classic_and_circuit()
	_test_advanced_session_matching_and_no_autoplay()
	_test_deviation_fallback_and_dead_end()
	_test_circuit_latch_and_role_identity()
	_test_stale_mismatch_and_mutation_isolation()
	_test_legal_but_nonwinning_witnesses_and_dead_end_board()
	_test_already_won()
	_test_bounds_and_unsolvable()
	_test_invalid_inputs()
	print("P2_03B_HINT_TESTS status=%s checks=%d failures=%d" % ["PASS" if failures == 0 else "FAIL", checks, failures])
	quit(0 if failures == 0 else 1)
