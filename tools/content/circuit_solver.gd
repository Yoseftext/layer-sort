extends RefCounted


## Bounded BFS over production Circuit transitions. Non-special tubes are symmetric;
## sensor and gate indices remain fixed during canonicalization.
static func solve(
	initial: GameState,
	max_states: int = 300000,
	timeout_ms: int = 5000
) -> Dictionary:
	if initial == null:
		return {"status": "FAIL", "reason": "INVALID_STATE"}
	if initial.circuit.is_empty():
		return {"status": "FAIL", "reason": "CIRCUIT_REQUIRED"}
	if max_states < 1:
		return {"status": "FAIL", "reason": "INVALID_STATE_BUDGET"}
	if timeout_ms < 0:
		return {"status": "FAIL", "reason": "INVALID_TIMEOUT"}

	var sensor_index: int = int(initial.circuit.get("sensor_tube", -1))
	var gate_index: int = int(initial.circuit.get("gate_tube", -1))
	if sensor_index < 0 or gate_index < 0:
		return {"status": "FAIL", "reason": "INVALID_CIRCUIT_INDICES"}
	if sensor_index >= initial.tubes.size() or gate_index >= initial.tubes.size():
		return {"status": "FAIL", "reason": "INVALID_CIRCUIT_INDICES"}
	if sensor_index == gate_index or not initial.circuit.has("target_colour"):
		return {"status": "FAIL", "reason": "INVALID_CIRCUIT_DEFINITION"}

	if WinRules.is_won(initial):
		return {
			"status": "SOLVABLE",
			"minimum_moves": 0,
			"solution": [],
			"expanded_states": 0,
			"visited_states": 1,
			"elapsed_ms": 0
		}

	var started_ms: int = Time.get_ticks_msec()
	var queue: Array[GameState] = []
	var tube_maps: Array[PackedInt32Array] = []
	var parents: PackedInt32Array = PackedInt32Array()
	var moves: Array = []

	var initial_map: PackedInt32Array = PackedInt32Array()
	initial_map.resize(initial.tubes.size())
	for tube_index: int in range(initial.tubes.size()):
		initial_map[tube_index] = tube_index

	var start_canon: Dictionary = _canonicalize_with_map(initial, initial_map, sensor_index, gate_index)
	var start_state: GameState = start_canon["state"] as GameState
	queue.append(start_state)
	tube_maps.append(start_canon["map"] as PackedInt32Array)
	parents.append(-1)
	moves.append([])

	var visited: Dictionary = {}
	visited[_state_key(start_state)] = true
	var head: int = 0

	while head < queue.size():
		var elapsed_ms: int = Time.get_ticks_msec() - started_ms
		if elapsed_ms >= timeout_ms:
			return _unknown("TIMEOUT", head, visited.size(), elapsed_ms)
		if visited.size() > max_states:
			return _unknown("STATE_BUDGET", head, visited.size(), elapsed_ms)

		var current_index: int = head
		var current: GameState = queue[current_index]
		var current_map: PackedInt32Array = tube_maps[current_index]
		head += 1
		if WinRules.is_won(current):
			return {
				"status": "SOLVABLE",
				"minimum_moves": current.move_count - initial.move_count,
				"solution": _reconstruct_solution(parents, moves, current_index),
				"expanded_states": head,
				"visited_states": visited.size(),
				"elapsed_ms": elapsed_ms
			}

		for source: int in range(current.tubes.size()):
			for destination: int in range(current.tubes.size()):
				var transition: Dictionary = MoveRules.pour(current, source, destination)
				if not bool(transition.get("ok", false)):
					continue
				var next_state: GameState = transition.get("state") as GameState
				if next_state == null:
					return {
						"status": "FAIL",
						"reason": "INVALID_TRANSITION_STATE",
						"expanded_states": head,
						"visited_states": visited.size()
					}
				var next_canon: Dictionary = _canonicalize_with_map(next_state, current_map, sensor_index, gate_index)
				next_state = next_canon["state"] as GameState
				var key: String = _state_key(next_state)
				if visited.has(key):
					continue
				visited[key] = true
				if visited.size() > max_states:
					return _unknown(
						"STATE_BUDGET",
						head,
						visited.size(),
						Time.get_ticks_msec() - started_ms
					)
				var orig_move: Array[int] = [current_map[source], current_map[destination]]
				queue.append(next_state)
				tube_maps.append(next_canon["map"] as PackedInt32Array)
				parents.append(current_index)
				moves.append(orig_move)

	return {
		"status": "UNSOLVABLE",
		"expanded_states": head,
		"visited_states": visited.size(),
		"elapsed_ms": Time.get_ticks_msec() - started_ms
	}


static func _canonicalize_with_map(
	state: GameState,
	orig_map: PackedInt32Array,
	sensor_index: int,
	gate_index: int
) -> Dictionary:
	var result: GameState = state.copy()
	var next_map: PackedInt32Array = orig_map.duplicate()
	var remaining: Array[TubeModel] = []
	var remaining_orig: PackedInt32Array = PackedInt32Array()
	for index: int in range(state.tubes.size()):
		if index != sensor_index and index != gate_index:
			remaining.append(state.tubes[index].copy())
			remaining_orig.append(orig_map[index])

	for index: int in range(1, remaining.size()):
		var item: TubeModel = remaining[index]
		var item_orig: int = remaining_orig[index]
		var cursor: int = index - 1
		while cursor >= 0:
			if _layers_key(remaining[cursor].layers) <= _layers_key(item.layers):
				break
			remaining[cursor + 1] = remaining[cursor]
			remaining_orig[cursor + 1] = remaining_orig[cursor]
			cursor -= 1
		remaining[cursor + 1] = item
		remaining_orig[cursor + 1] = item_orig

	var remaining_index: int = 0
	for tube_index: int in range(result.tubes.size()):
		if tube_index == sensor_index or tube_index == gate_index:
			continue
		result.tubes[tube_index] = remaining[remaining_index]
		next_map[tube_index] = remaining_orig[remaining_index]
		remaining_index += 1
	return {"state": result, "map": next_map}


static func _reconstruct_solution(parents: PackedInt32Array, moves: Array, goal_index: int) -> Array:
	var path: Array = []
	var cursor: int = goal_index
	while cursor > 0:
		path.append(moves[cursor])
		cursor = parents[cursor]
	path.reverse()
	return path


static func _state_key(state: GameState) -> String:
	var parts: PackedStringArray = ["1" if state.circuit_open else "0"]
	for tube: TubeModel in state.tubes:
		parts.append(_layers_key(tube.layers))
	return "|".join(parts)


static func _layers_key(layers: Array[int]) -> String:
	var parts: PackedStringArray = []
	for colour: int in layers:
		parts.append(str(colour))
	return "%d:%s" % [layers.size(), ",".join(parts)]


static func _unknown(
	reason: String,
	expanded_states: int,
	visited_states: int,
	elapsed_ms: int
) -> Dictionary:
	return {
		"status": "UNKNOWN",
		"reason": reason,
		"expanded_states": expanded_states,
		"visited_states": visited_states,
		"elapsed_ms": elapsed_ms
	}
