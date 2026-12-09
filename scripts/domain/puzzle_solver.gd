extends RefCounted


## Unified bounded BFS solver for Classic and Circuit GameState instances.
## Uses MoveRules.pour and WinRules.is_won directly without duplicating game rules.
const DEFAULT_MAX_STATES: int = 300000
const DEFAULT_TIMEOUT_MS: int = 5000
const DEFAULT_MAX_MEMORY_BYTES: int = 134217728


static func solve(
	initial: GameState,
	max_states: int = DEFAULT_MAX_STATES,
	timeout_ms: int = DEFAULT_TIMEOUT_MS,
	max_memory_bytes: int = DEFAULT_MAX_MEMORY_BYTES
) -> Dictionary:
	var validation_reason: String = _validate_input(initial, max_states, timeout_ms, max_memory_bytes)
	if not validation_reason.is_empty():
		return _invalid_input(validation_reason)

	if WinRules.is_won(initial):
		return {
			"status": "SOLVABLE",
			"optimal": true,
			"minimum_moves": 0,
			"solution": [],
			"expanded_states": 0,
			"visited_states": 1,
			"search_legal_moves": 0,
			"elapsed_ms": 0,
			"estimated_bytes": 0
		}

	var sensor_index: int = -1
	var gate_index: int = -1
	if not initial.circuit.is_empty():
		sensor_index = int(initial.circuit["sensor_tube"])
		gate_index = int(initial.circuit["gate_tube"])

	var started_ms: int = Time.get_ticks_msec()
	var queue: Array[GameState] = []
	var tube_maps: Array[PackedInt32Array] = []
	var parents: PackedInt32Array = PackedInt32Array()
	var moves: Array = []

	var tube_count: int = initial.tubes.size()
	var initial_map: PackedInt32Array = PackedInt32Array()
	initial_map.resize(tube_count)
	for tube_index: int in range(tube_count):
		initial_map[tube_index] = tube_index

	var start_canon: Dictionary = _canonicalize_with_map(initial, initial_map, sensor_index, gate_index)
	var start_state: GameState = start_canon["state"] as GameState
	var start_key: String = _state_key(start_state)
	var start_bytes: int = _estimate_state_bytes(start_state, start_key)
	if start_bytes > max_memory_bytes:
		return _unknown("MEMORY_BUDGET", 0, 0, Time.get_ticks_msec() - started_ms, 0, 0)

	queue.append(start_state)
	tube_maps.append(start_canon["map"] as PackedInt32Array)
	parents.append(-1)
	moves.append([])

	var visited: Dictionary = {}
	visited[start_key] = true
	var estimated_bytes: int = start_bytes
	var head: int = 0
	var search_legal_moves: int = 0

	while head < queue.size():
		var elapsed_ms: int = Time.get_ticks_msec() - started_ms
		if elapsed_ms >= timeout_ms:
			return _unknown("TIMEOUT", head, visited.size(), elapsed_ms, estimated_bytes, search_legal_moves)

		var current_index: int = head
		var current: GameState = queue[current_index]
		var current_map: PackedInt32Array = tube_maps[current_index]
		head += 1

		if WinRules.is_won(current):
			return {
				"status": "SOLVABLE",
				"optimal": true,
				"minimum_moves": current.move_count - initial.move_count,
				"solution": _reconstruct_solution(parents, moves, current_index),
				"expanded_states": head,
				"visited_states": visited.size(),
				"search_legal_moves": search_legal_moves,
				"elapsed_ms": elapsed_ms,
				"estimated_bytes": estimated_bytes
			}

		for source: int in range(tube_count):
			for destination: int in range(tube_count):
				if source == destination:
					continue
				var transition: Dictionary = MoveRules.pour(current, source, destination)
				if not bool(transition.get("ok", false)):
					continue
				search_legal_moves += 1
				var next_state: GameState = transition.get("state") as GameState
				if next_state == null:
					return _unknown(
						"INVALID_TRANSITION_STATE",
						head,
						visited.size(),
						Time.get_ticks_msec() - started_ms,
						estimated_bytes,
						search_legal_moves
					)
				var next_canon: Dictionary = _canonicalize_with_map(next_state, current_map, sensor_index, gate_index)
				next_state = next_canon["state"] as GameState
				var key: String = _state_key(next_state)
				if visited.has(key):
					continue
				var now_elapsed_ms: int = Time.get_ticks_msec() - started_ms
				if now_elapsed_ms >= timeout_ms:
					return _unknown("TIMEOUT", head, visited.size(), now_elapsed_ms, estimated_bytes, search_legal_moves)
				if visited.size() + 1 > max_states:
					return _unknown("STATE_BUDGET", head, visited.size(), now_elapsed_ms, estimated_bytes, search_legal_moves)
				var next_bytes: int = _estimate_state_bytes(next_state, key)
				if estimated_bytes + next_bytes > max_memory_bytes:
					return _unknown("MEMORY_BUDGET", head, visited.size(), now_elapsed_ms, estimated_bytes, search_legal_moves)

				visited[key] = true
				estimated_bytes += next_bytes
				var orig_move: Array[int] = [current_map[source], current_map[destination]]
				queue.append(next_state)
				tube_maps.append(next_canon["map"] as PackedInt32Array)
				parents.append(current_index)
				moves.append(orig_move)

	return {
		"status": "UNSOLVABLE",
		"expanded_states": head,
		"visited_states": visited.size(),
		"search_legal_moves": search_legal_moves,
		"elapsed_ms": Time.get_ticks_msec() - started_ms,
		"estimated_bytes": estimated_bytes
	}


static func _validate_input(
	initial: GameState,
	max_states: int,
	timeout_ms: int,
	max_memory_bytes: int
) -> String:
	if initial == null:
		return "NULL_STATE"
	if max_states < 1:
		return "INVALID_STATE_BUDGET"
	if timeout_ms < 0:
		return "INVALID_TIMEOUT"
	if max_memory_bytes < 1:
		return "INVALID_MEMORY_BOUND"
	if initial.capacity < 1:
		return "INVALID_CAPACITY"
	if initial.tubes.size() < 2:
		return "INVALID_TUBES"
	if initial.move_count < 0:
		return "INVALID_MOVE_COUNT"

	var total_layers: int = 0
	for tube: TubeModel in initial.tubes:
		if tube == null:
			return "INVALID_TUBE_STATE"
		if tube.layers.size() > initial.capacity:
			return "INVALID_TUBE_STATE"
		total_layers += tube.layers.size()
		for colour: int in tube.layers:
			if colour < 0:
				return "INVALID_TUBE_STATE"
	if total_layers == 0:
		return "EMPTY_BOARD"

	if not initial.circuit.is_empty():
		var circuit: Dictionary = initial.circuit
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
		if sensor_tube < 0 or sensor_tube >= initial.tubes.size():
			return "INVALID_CIRCUIT"
		if gate_tube < 0 or gate_tube >= initial.tubes.size():
			return "INVALID_CIRCUIT"
		if sensor_tube == gate_tube or target_colour < 0:
			return "INVALID_CIRCUIT"

	return ""


static func _is_finite_int(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) == TYPE_FLOAT:
		var number: float = value
		return is_finite(number) and number == floor(number)
	return false


static func _canonicalize_with_map(
	state: GameState,
	orig_map: PackedInt32Array,
	sensor_index: int,
	gate_index: int
) -> Dictionary:
	var result: GameState = state.copy()
	var next_map: PackedInt32Array = orig_map.duplicate()
	var remaining: Array[TubeModel] = []
	var remaining_keys: PackedStringArray = PackedStringArray()
	var remaining_orig: PackedInt32Array = PackedInt32Array()

	for index: int in range(state.tubes.size()):
		if index != sensor_index and index != gate_index:
			var tube_copy: TubeModel = state.tubes[index].copy()
			remaining.append(tube_copy)
			remaining_keys.append(_layers_key(tube_copy.layers))
			remaining_orig.append(orig_map[index])

	for index: int in range(1, remaining.size()):
		var item: TubeModel = remaining[index]
		var item_key: String = remaining_keys[index]
		var item_orig: int = remaining_orig[index]
		var cursor: int = index - 1
		while cursor >= 0:
			if remaining_keys[cursor] <= item_key:
				break
			remaining[cursor + 1] = remaining[cursor]
			remaining_keys[cursor + 1] = remaining_keys[cursor]
			remaining_orig[cursor + 1] = remaining_orig[cursor]
			cursor -= 1
		remaining[cursor + 1] = item
		remaining_keys[cursor + 1] = item_key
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
	var tag: String = "N"
	if not state.circuit.is_empty():
		tag = "C1" if state.circuit_open else "C0"
	var parts: PackedStringArray = [tag]
	for tube: TubeModel in state.tubes:
		parts.append(_layers_key(tube.layers))
	return "|".join(parts)


static func _layers_key(layers: Array[int]) -> String:
	var parts: PackedStringArray = []
	for colour: int in layers:
		parts.append(str(colour))
	return "%d:%s" % [layers.size(), ",".join(parts)]


static func _estimate_state_bytes(state: GameState, key: String) -> int:
	return key.length() * 2 + 192 + state.tubes.size() * (state.capacity * 8 + 64)


static func _invalid_input(reason: String) -> Dictionary:
	return {
		"status": "INVALID_INPUT",
		"reason": reason,
		"expanded_states": 0,
		"visited_states": 0,
		"search_legal_moves": 0,
		"elapsed_ms": 0,
		"estimated_bytes": 0
	}


static func _unknown(
	reason: String,
	expanded_states: int,
	visited_states: int,
	elapsed_ms: int,
	estimated_bytes: int,
	search_legal_moves: int = 0
) -> Dictionary:
	return {
		"status": "UNKNOWN",
		"reason": reason,
		"expanded_states": expanded_states,
		"visited_states": visited_states,
		"search_legal_moves": search_legal_moves,
		"elapsed_ms": elapsed_ms,
		"estimated_bytes": estimated_bytes
	}
