extends RefCounted

## Read-only bounded solver measurement helper for Classic and Circuit GameState snapshots.
## Never mutates caller snapshots and never duplicates MoveRules, WinRules, or PuzzleSolver rules.
##
## IMPORTANT: Solver search cost (visited_states, expanded_states, search_legal_moves,
## search_time_ms, estimated_bytes, and even minimum_moves) is a structural search-budget
## measurement ONLY and does NOT equal human puzzle difficulty.
##
## Returned Dictionary fields:
## - status (String): "SOLVABLE", "UNSOLVABLE", "UNKNOWN", or "INVALID_INPUT".
## - reason (String): Exact solver reason code when status is "UNKNOWN" or "INVALID_INPUT"; "" otherwise.
## - minimum_moves (int, conditional): Included ONLY when status == "SOLVABLE" and optimal == true
##   (including 0 when WinRules.is_won(initial) is true). Omitted for UNSOLVABLE, UNKNOWN, and INVALID_INPUT.
## - visited_states (int): Distinct canonical states admitted to the solver visited set (0 on INVALID_INPUT
##   or pre-admission MEMORY_BUDGET).
## - expanded_states (int): Canonical states popped from the BFS queue and checked/expanded.
## - root_legal_moves (int): Count of directed (source, destination) pairs with source != destination
##   where MoveRules.validate(initial, source, destination).is_empty() on a valid initial state; 0 on INVALID_INPUT.
## - search_legal_moves (int): Count of directed MoveRules.pour(current, source, destination) calls
##   that returned ok == true during BFS expansion (0 at already-won root or INVALID_INPUT).
## - mechanics (Dictionary): Deep-copied snapshot of active mechanics on a valid initial state
##   (e.g. {"active": ["layer_circuit"], "layer_circuit": {...}, "circuit_open": bool} when Circuit is present,
##   or {"active": []} for Classic / INVALID_INPUT). Does not assign or infer human difficulty.
## - search_time_ms (float): Monotonic elapsed wall-clock duration of the bounded solver call in milliseconds.
## - search_time_unit (String): Stated unit for search_time_ms ("ms").
## - limits (Dictionary): Applied solver bounds {"max_states": int, "timeout_ms": int, "max_memory_bytes": int}.
## - estimated_bytes (int): Solver's deterministic byte estimate for admitted states.
const PuzzleSolver = preload("res://scripts/domain/puzzle_solver.gd")
const SEARCH_TIME_UNIT: String = "ms"


## Measures structural solver metrics for `initial` under the given bounded search limits.
## Caller `initial` is never mutated. Note: search cost metrics do NOT measure human difficulty.
static func measure(
	initial: GameState,
	max_states: int = PuzzleSolver.DEFAULT_MAX_STATES,
	timeout_ms: int = PuzzleSolver.DEFAULT_TIMEOUT_MS,
	max_memory_bytes: int = PuzzleSolver.DEFAULT_MAX_MEMORY_BYTES
) -> Dictionary:
	var started_usec: int = Time.get_ticks_usec()
	var solver_res: Dictionary = PuzzleSolver.solve(initial, max_states, timeout_ms, max_memory_bytes)
	var elapsed_usec: int = maxi(0, Time.get_ticks_usec() - started_usec)
	var search_time_ms: float = float(elapsed_usec) / 1000.0

	var status: String = str(solver_res.get("status", "INVALID_INPUT"))
	var reason: String = ""
	if status == "UNKNOWN" or status == "INVALID_INPUT":
		reason = str(solver_res.get("reason", ""))

	var root_legal_moves: int = 0
	var mechanics: Dictionary = {"active": []}
	if status != "INVALID_INPUT" and initial != null:
		root_legal_moves = _count_root_legal_moves(initial)
		mechanics = _snapshot_mechanics(initial)

	var metrics: Dictionary = {
		"status": status,
		"reason": reason,
		"visited_states": int(solver_res.get("visited_states", 0)),
		"expanded_states": int(solver_res.get("expanded_states", 0)),
		"root_legal_moves": root_legal_moves,
		"search_legal_moves": int(solver_res.get("search_legal_moves", 0)),
		"mechanics": mechanics,
		"search_time_ms": search_time_ms,
		"search_time_unit": SEARCH_TIME_UNIT,
		"limits": {
			"max_states": max_states,
			"timeout_ms": timeout_ms,
			"max_memory_bytes": max_memory_bytes,
		},
		"estimated_bytes": int(solver_res.get("estimated_bytes", 0)),
	}

	if status == "SOLVABLE" and bool(solver_res.get("optimal", false)):
		if initial != null and WinRules.is_won(initial):
			metrics["minimum_moves"] = 0
		elif solver_res.has("minimum_moves"):
			metrics["minimum_moves"] = int(solver_res["minimum_moves"])

	return metrics


static func _count_root_legal_moves(state: GameState) -> int:
	if state == null:
		return 0
	var tube_count: int = state.tubes.size()
	var legal_count: int = 0
	for source: int in range(tube_count):
		for destination: int in range(tube_count):
			if source == destination:
				continue
			if MoveRules.validate(state, source, destination).is_empty():
				legal_count += 1
	return legal_count


static func _snapshot_mechanics(state: GameState) -> Dictionary:
	if state == null or state.circuit.is_empty():
		return {"active": []}
	return {
		"active": ["layer_circuit"],
		"layer_circuit": state.circuit.duplicate(true),
		"circuit_open": state.circuit_open,
	}
