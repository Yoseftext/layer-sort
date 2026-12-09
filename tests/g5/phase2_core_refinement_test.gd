extends SceneTree

## P2.04 UI-independent verification for core domain & session semantics.
## Run: godot --headless --path . --script res://tests/g5/phase2_core_refinement_test.gd

var checks: int = 0
var failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr("P2_04_FAIL: " + message)


func _run() -> void:
	_test_copy_isolation_and_pure_transitions()
	_test_rejection_without_mutation()
	_test_circuit_gate_and_latch()
	_test_undo_and_restart()
	_test_campaign_20_levels_non_regression()
	print("P2_04_CORE_REFINEMENT_TESTS status=%s checks=%d failures=%d" % [
		"PASS" if failures == 0 else "FAIL",
		checks,
		failures,
	])
	quit(0 if failures == 0 else 1)


func _board(rows: Array, circuit_def: Dictionary = {}, capacity: int = 4) -> GameState:
	var state: GameState = GameState.new()
	state.level_id = "test_board"
	state.capacity = capacity
	state.circuit = circuit_def.duplicate(true)
	for raw: Array in rows:
		var layers: Array[int] = []
		for colour: int in raw:
			layers.append(colour)
		state.tubes.append(TubeModel.new(layers))
	return state


func _circuit_def(sensor: int, gate: int, target: int) -> Dictionary:
	return {
		"name": "layer_circuit",
		"version": 1,
		"sensor_tube": sensor,
		"gate_tube": gate,
		"target_colour": target,
	}


func _colour_counts(state: GameState) -> Dictionary:
	var totals: Dictionary = {}
	for tube: TubeModel in state.tubes:
		for colour: int in tube.layers:
			totals[colour] = int(totals.get(colour, 0)) + 1
	return totals


func _assert_pure_pour(state: GameState, source: int, dest: int, expected_moved: int, label: String) -> GameState:
	var before_id: String = state.identity()
	var before_counts: Dictionary = _colour_counts(state)
	var before_moves: int = state.move_count
	var result: Dictionary = MoveRules.pour(state, source, dest)
	_check(result.ok and String(result.reason).is_empty(), label + ": pour succeeds")
	if expected_moved >= 0:
		_check(int(result.moved) == expected_moved, label + ": expected moved count")
	else:
		_check(int(result.moved) > 0, label + ": positive moved count")
	_check(state.identity() == before_id, label + ": original state unchanged")
	if not result.ok:
		return state
	var next_state: GameState = result.state
	_check(next_state != state, label + ": returns distinct GameState")
	_check(next_state.move_count == before_moves + 1, label + ": increments move_count")
	_check(_colour_counts(next_state) == before_counts, label + ": colour conservation")
	return next_state


func _assert_move_rejected(state: GameState, source: int, dest: int, expected_reason: String, label: String) -> void:
	var before_id: String = state.identity()
	var before_open: bool = state.circuit_open
	_check(MoveRules.validate(state, source, dest) == expected_reason, label + ": validate reason " + expected_reason)
	var result: Dictionary = MoveRules.pour(state, source, dest)
	_check(not result.ok and String(result.reason) == expected_reason and int(result.moved) == 0, label + ": pour rejected " + expected_reason)
	_check(result.state == state and state.identity() == before_id and state.circuit_open == before_open, label + ": pour rejection leaves original unchanged")


func _assert_session_rejected(session: GameSession, source: int, dest: int, expected_reason: String, label: String) -> void:
	var before_id: String = session.snapshot().identity()
	var before_history: int = session.history_size()
	var before_locked: bool = session.animation_locked
	var result: Dictionary = session.submit(source, dest)
	_check(not result.ok and String(result.reason) == expected_reason and int(result.moved) == 0, label + ": session rejected " + expected_reason)
	_check(
		session.snapshot().identity() == before_id
		and session.history_size() == before_history
		and session.animation_locked == before_locked,
		label + ": session rejection preserves state/history/lock"
	)


func _test_copy_isolation_and_pure_transitions() -> void:
	var tube_a: TubeModel = TubeModel.new([0, 1, 1])
	var tube_b: TubeModel = tube_a.copy()
	tube_b.layers.append(2)
	tube_b.layers[0] = 9
	_check(tube_a.layers == [0, 1, 1] and tube_a.top() == 1 and tube_a.top_group_size() == 2, "TubeModel.copy isolates layers")
	var empty_tube: TubeModel = TubeModel.new()
	_check(empty_tube.top() == -1 and empty_tube.top_group_size() == 0, "empty TubeModel top/group size")

	var state_a: GameState = _board([[0, 1], [2], []], _circuit_def(0, 1, 0))
	state_a.move_count = 3
	state_a.circuit_open = true
	var state_b: GameState = state_a.copy()
	_check(state_b.identity() == state_a.identity() and state_b.puzzle_id == state_a.level_id, "GameState.copy preserves identity")
	state_b.tubes[0].layers.clear()
	state_b.circuit["target_colour"] = 99
	state_b.circuit_open = false
	state_b.move_count = 99
	state_b.level_id = "mutated"
	_check(
		state_a.tubes[0].layers == [0, 1]
		and int(state_a.circuit.target_colour) == 0
		and state_a.circuit_open
		and state_a.move_count == 3
		and state_a.level_id == "test_board",
		"GameState.copy deep-isolates tubes, circuit dict, and scalars"
	)

	var pour_base: GameState = _board([[1, 0, 0], [2, 0], []])
	var to_empty: GameState = _assert_pure_pour(pour_base, 0, 2, 2, "full top group to empty")
	_check(to_empty.tubes[0].layers == [1] and to_empty.tubes[2].layers == [0, 0], "source/dest after empty pour")
	var to_match: GameState = _assert_pure_pour(pour_base, 0, 1, 2, "matching non-empty pour")
	_check(to_match.tubes[0].layers == [1] and to_match.tubes[1].layers == [2, 0, 0, 0], "source/dest after matching pour")

	var partial: GameState = _board([[2, 1, 1, 1], [0, 1, 1], []])
	var partial_next: GameState = _assert_pure_pour(partial, 0, 1, 1, "capacity-capped partial pour")
	_check(partial_next.tubes[0].layers == [2, 1, 1] and partial_next.tubes[1].layers == [0, 1, 1, 1], "partial pour remainder and fill")

	var initial: GameState = _board([[0, 1], [1], []], _circuit_def(0, 1, 0))
	var session: GameSession = GameSession.new(initial)
	initial.tubes[0].layers.clear()
	initial.circuit_open = true
	_check(session.snapshot().tubes[0].layers == [0, 1] and not session.snapshot().circuit_open, "GameSession copies initial state")
	var external: GameState = session.snapshot()
	external.tubes[0].layers.clear()
	external.circuit_open = true
	_check(session.snapshot().tubes[0].layers == [0, 1] and not session.snapshot().circuit_open, "GameSession snapshot cannot mutate session")


func _test_rejection_without_mutation() -> void:
	var classic: GameState = _board([[0], [1], [0, 0, 0, 0], []])
	_assert_move_rejected(classic, -1, 3, "INVALID_INDEX", "negative source")
	_assert_move_rejected(classic, 0, -1, "INVALID_INDEX", "negative dest")
	_assert_move_rejected(classic, 4, 3, "INVALID_INDEX", "overflow source")
	_assert_move_rejected(classic, 0, 4, "INVALID_INDEX", "overflow dest")
	_assert_move_rejected(classic, 0, 0, "SAME_TUBE", "same tube")
	_assert_move_rejected(classic, 3, 0, "EMPTY_SOURCE", "empty source")
	_assert_move_rejected(classic, 0, 2, "FULL_DESTINATION", "full destination")
	_assert_move_rejected(classic, 0, 1, "COLOUR_MISMATCH", "colour mismatch")

	var session: GameSession = GameSession.new(classic)
	_assert_session_rejected(session, -1, 3, "INVALID_INDEX", "session invalid index")
	_assert_session_rejected(session, 0, 0, "SAME_TUBE", "session same tube")
	_assert_session_rejected(session, 3, 0, "EMPTY_SOURCE", "session empty source")
	_assert_session_rejected(session, 0, 2, "FULL_DESTINATION", "session full dest")
	_assert_session_rejected(session, 0, 1, "COLOUR_MISMATCH", "session colour mismatch")
	_check(session.submit(0, 3).ok, "valid session commit locks animation")
	_assert_session_rejected(session, 1, 0, "ANIMATING", "session animation lock rejects valid move")
	_assert_session_rejected(session, 0, 1, "ANIMATING", "session animation lock rejects invalid move")

	var winning: GameSession = GameSession.new(_board([[0, 0, 0], [0], []]))
	var win_res: Dictionary = winning.submit(1, 0)
	_check(win_res.ok and bool(win_res.won), "winning move commits")
	winning.finish_animation()
	_assert_session_rejected(winning, 0, 2, "ALREADY_WON", "session rejects moves after win")


func _test_circuit_gate_and_latch() -> void:
	var valid_def: Dictionary = _circuit_def(0, 1, 1)
	_check(CircuitRules.parse([], 4, 2).ok and CircuitRules.parse([], 4, 2).definition.is_empty(), "empty mechanics parses")
	_check(CircuitRules.parse([valid_def], 4, 3).ok, "valid circuit parses")
	_check(not CircuitRules.parse([valid_def, valid_def], 4, 3).ok, "duplicate circuit rejected")
	_check(not CircuitRules.parse("bad", 4, 3).ok, "non-array mechanics rejected")
	for bad_pair: Array in [
		["version", 2],
		["name", "other"],
		["sensor_tube", 1],
		["gate_tube", 9],
		["target_colour", -1],
		["target_colour", 3],
		["sensor_tube", 0.5],
	]:
		var malformed: Dictionary = valid_def.duplicate(true)
		malformed[String(bad_pair[0])] = bad_pair[1]
		_check(not CircuitRules.parse([malformed], 4, 3).ok, "invalid circuit field rejected: " + String(bad_pair[0]))

	# Uncover activation: pouring top non-target off sensor_tube=0 exposes target_colour=1.
	var uncover_state: GameState = _board([[1, 2], [1, 1], [2], []], _circuit_def(0, 1, 1))
	_check(not CircuitRules.blocked(uncover_state, 0) and CircuitRules.blocked(uncover_state, 1), "only gate_tube blocked while closed")
	_assert_move_rejected(uncover_state, 0, 1, "GATE_CLOSED", "closed gate blocks destination")
	_assert_move_rejected(uncover_state, 1, 2, "GATE_CLOSED", "closed gate blocks source")
	_assert_move_rejected(uncover_state, 1, 3, "GATE_CLOSED", "closed gate blocks source to empty")
	var wrong_probe: GameState = uncover_state.copy()
	CircuitRules.after_pour(wrong_probe)
	_check(not wrong_probe.circuit_open, "non-target sensor top does not open latch")
	wrong_probe.tubes[0] = TubeModel.new()
	CircuitRules.after_pour(wrong_probe)
	_check(not wrong_probe.circuit_open, "empty sensor does not open latch")

	var uncovered: GameState = _assert_pure_pour(uncover_state, 0, 2, 1, "uncover sensor target")
	_check(uncovered.circuit_open and uncovered.tubes[0].top() == 1, "uncovering target opens latch")
	_check(MoveRules.validate(uncovered, 1, 3).is_empty(), "gate unblocked as source after uncover")
	var from_gate: GameState = _assert_pure_pour(uncovered, 1, 3, 2, "pour from unblocked gate")
	_check(from_gate.tubes[1].layers.is_empty() and MoveRules.validate(from_gate, 3, 1).is_empty(), "gate unblocked as destination after open")
	var into_gate: GameState = _assert_pure_pour(from_gate, 3, 1, 2, "pour into unblocked gate")
	_check(into_gate.tubes[1].layers == [1, 1], "pour into gate succeeds once open")

	# Pour-onto activation, latch persistence (empty + covered by non-target), WinRules, and Undo.
	var pour_onto_initial: GameState = _board([[0, 0], [1, 1, 1, 1], [], [2]], _circuit_def(0, 1, 0))
	var session: GameSession = GameSession.new(pour_onto_initial)
	_assert_session_rejected(session, 1, 2, "GATE_CLOSED", "session closed gate blocks before activation")
	_check(session.submit(0, 2).ok and not session.snapshot().circuit_open, "emptying sensor keeps latch closed")
	session.finish_animation()
	var pre_activate_id: String = session.snapshot().identity()
	var act_res: Dictionary = session.submit(2, 0)
	_check(act_res.ok and session.snapshot().circuit_open, "pour-onto target opens latch")
	session.finish_animation()
	var post_activate_id: String = session.snapshot().identity()
	_check(session.submit(0, 2).ok and session.snapshot().circuit_open, "emptying sensor after activation preserves latch")
	session.finish_animation()
	_check(session.submit(3, 0).ok and session.snapshot().circuit_open and session.snapshot().tubes[0].top() == 2, "covering sensor with non-target preserves latch")
	_check(session.undo() and session.snapshot().circuit_open, "undo post-activation move keeps latch open")
	_check(session.undo() and session.snapshot().identity() == post_activate_id and session.snapshot().circuit_open, "undo second post-activation move keeps latch open")
	_check(session.undo() and session.snapshot().identity() == pre_activate_id and not session.snapshot().circuit_open, "undo activating move closes latch atomically")

	var sorted_closed: GameState = _board([[0, 0, 0, 0], [1, 1, 1, 1], []], _circuit_def(0, 1, 0))
	_check(not WinRules.is_won(sorted_closed), "WinRules requires open latch on Circuit board")
	sorted_closed.circuit_open = true
	_check(WinRules.is_won(sorted_closed), "WinRules accepts sorted Circuit board with open latch")


func _test_undo_and_restart() -> void:
	for is_circuit: bool in [false, true]:
		var label: String = "circuit" if is_circuit else "classic"
		var circuit: Dictionary = _circuit_def(1, 2, 0) if is_circuit else {}
		var board: GameState = _board([[0], [0, 0, 0], []], circuit)
		var session: GameSession = GameSession.new(board)
		var initial_id: String = session.snapshot().identity()
		for _i: int in range(3):
			_check(not session.undo(), label + ": repeated empty undo returns false")
		_check(session.snapshot().identity() == initial_id, label + ": empty undo preserves state")

		# Undo during animation lock (winning move also tests post-win undo + latch restore).
		var win_res: Dictionary = session.submit(0, 1)
		_check(win_res.ok and session.animation_locked, label + ": submit sets animation lock")
		if is_circuit:
			_check(bool(win_res.won) and session.snapshot().circuit_open, "circuit win activates latch")
		else:
			_check(bool(win_res.won) and WinRules.is_won(session.snapshot()), "classic win reached")
		_check(session.undo() and not session.animation_locked and session.snapshot().identity() == initial_id, label + ": undo during animation/win lock restores initial state and clears lock")
		_check(not WinRules.is_won(session.snapshot()), label + ": undo after win leaves non-won state")

		# Restart during animation/win lock clears state, history, latch, and lock.
		_check(session.submit(0, 1).ok and session.animation_locked, label + ": recommit before restart")
		session.restart()
		_check(
			session.snapshot().identity() == initial_id
			and session.history_size() == 0
			and not session.animation_locked
			and not session.snapshot().circuit_open
			and not session.undo(),
			label + ": restart resets board, history, lock, and latch"
		)

	# Bounded MAX_HISTORY (512) cycle.
	var cyclic: GameSession = GameSession.new(_board([[0], [1], [], []]))
	var cycle_start: String = cyclic.snapshot().identity()
	for step: int in range(GameSession.MAX_HISTORY):
		var src: int = 0 if step % 2 == 0 else 2
		var dst: int = 2 if step % 2 == 0 else 0
		_check(cyclic.submit(src, dst).ok, "bounded history commit %d" % step)
		cyclic.finish_animation()
	_check(cyclic.history_size() == GameSession.MAX_HISTORY and cyclic.snapshot().move_count == GameSession.MAX_HISTORY, "MAX_HISTORY reached")
	_assert_session_rejected(cyclic, 0, 2, "HISTORY_FULL", "513th commit rejected with HISTORY_FULL")
	for step: int in range(GameSession.MAX_HISTORY):
		_check(cyclic.undo(), "bounded history undo %d" % step)
	_check(cyclic.snapshot().identity() == cycle_start and cyclic.history_size() == 0 and not cyclic.undo(), "full bounded undo restores initial")


func _test_campaign_20_levels_non_regression() -> void:
	var catalog_res: Dictionary = LevelCatalog.load_catalog()
	_check(catalog_res.ok, "catalog loads")
	if not catalog_res.ok:
		return
	var catalog: LevelCatalog = catalog_res.catalog
	_check(catalog.available_level_ids.size() == 20, "catalog lists 20 shipped levels")

	var raw_solutions: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://tests/campaign/solutions.json"))
	_check(raw_solutions is Dictionary, "solutions.json parses as Dictionary")
	if not (raw_solutions is Dictionary):
		return
	var solutions: Dictionary = raw_solutions

	for number: int in range(1, 21):
		var level_id: String = "level_%03d" % number
		_check(catalog.available_level_ids.has(level_id), "catalog has " + level_id)
		_check(solutions.has(level_id), "solutions.json has " + level_id)
		var loaded: Dictionary = LevelLoader.load_from_catalog(catalog, level_id)
		_check(loaded.ok, "LevelLoader loads " + level_id)
		if not loaded.ok or not solutions.has(level_id):
			continue
		var initial: GameState = loaded.state
		var is_circuit_level: bool = number == 15 or number == 17 or number == 19
		_check(initial.circuit.is_empty() == (not is_circuit_level), level_id + " expected mechanic presence")
		_check(not initial.circuit_open and not WinRules.is_won(initial), level_id + " starts closed/unwon")

		var entry: Dictionary = solutions[level_id]
		var path: Array = entry.get("solution", [])
		_check(path.size() == int(entry.get("moves", -1)) and path.size() > 0, level_id + " solution length matches moves")

		var initial_counts: Dictionary = _colour_counts(initial)
		var pure_state: GameState = initial.copy()
		var session: GameSession = GameSession.new(initial)
		for step_idx: int in range(path.size()):
			var pair: Array = path[step_idx]
			var src: int = int(pair[0])
			var dst: int = int(pair[1])
			var pure_next: GameState = _assert_pure_pour(pure_state, src, dst, -1, "%s step %d" % [level_id, step_idx])
			var sess_res: Dictionary = session.submit(src, dst)
			_check(sess_res.ok, "%s session step %d commits" % [level_id, step_idx])
			session.finish_animation()
			pure_state = pure_next
			var snap: GameState = session.snapshot()
			_check(snap.identity() == pure_state.identity(), "%s step %d MoveRules/GameSession parity" % [level_id, step_idx])
			_check(_colour_counts(snap) == initial_counts, "%s step %d colour conservation" % [level_id, step_idx])
			var expected_won: bool = step_idx == path.size() - 1
			_check(WinRules.is_won(pure_state) == expected_won and WinRules.is_won(snap) == expected_won, "%s step %d win timing" % [level_id, step_idx])

		_check(session.history_size() == path.size() and session.snapshot().move_count == path.size(), level_id + " final move/history count")
		_assert_session_rejected(session, 0, 1, "ALREADY_WON", level_id + " post-win reject")
		_check(session.undo() and not WinRules.is_won(session.snapshot()), level_id + " undo from win")
		session.restart()
		_check(session.snapshot().identity() == initial.identity() and session.history_size() == 0, level_id + " restart restores initial")
