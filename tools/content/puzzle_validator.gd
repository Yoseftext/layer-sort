extends SceneTree

const CircuitSolver = preload("res://tools/content/circuit_solver.gd")
const SUPPORTED_LEVEL_IDS: Array[int] = [15, 17, 19]
const DEFAULT_LEVEL_IDS: Array[int] = [15, 17, 19]
const DEFAULT_MAX_STATES: int = 300000
const DEFAULT_TIMEOUT_MS: int = 5000


func _initialize() -> void:
	var level_ids: Array[int] = []
	var max_states: int = DEFAULT_MAX_STATES
	var timeout_ms: int = DEFAULT_TIMEOUT_MS
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var index: int = 0

	while index < args.size():
		var option: String = args[index]
		if option == "--help" or option == "-h":
			print("Usage: puzzle-validator.sh [--level 15|17|19] [--max-states N] [--timeout-ms N]")
			quit(0)
			return
		elif option == "--level":
			if index + 1 >= args.size():
				_finish("FAIL", "MISSING_LEVEL_VALUE", 1)
				return
			index += 1
			if not args[index].is_valid_int():
				_finish("FAIL", "INVALID_LEVEL_VALUE", 1)
				return
			var level_id: int = int(args[index])
			if not SUPPORTED_LEVEL_IDS.has(level_id) or level_ids.has(level_id):
				_finish("FAIL", "UNSUPPORTED_OR_DUPLICATE_LEVEL", 1)
				return
			level_ids.append(level_id)
		elif option == "--max-states":
			if index + 1 >= args.size():
				_finish("FAIL", "MISSING_MAX_STATES_VALUE", 1)
				return
			index += 1
			if not args[index].is_valid_int():
				_finish("FAIL", "INVALID_MAX_STATES_VALUE", 1)
				return
			max_states = int(args[index])
			if max_states < 1:
				_finish("FAIL", "INVALID_MAX_STATES_VALUE", 1)
				return
		elif option == "--timeout-ms":
			if index + 1 >= args.size():
				_finish("FAIL", "MISSING_TIMEOUT_VALUE", 1)
				return
			index += 1
			if not args[index].is_valid_int():
				_finish("FAIL", "INVALID_TIMEOUT_VALUE", 1)
				return
			timeout_ms = int(args[index])
			if timeout_ms < 0:
				_finish("FAIL", "INVALID_TIMEOUT_VALUE", 1)
				return
		else:
			_finish("FAIL", "UNKNOWN_ARGUMENT_" + option, 1)
			return
		index += 1

	if level_ids.is_empty():
		level_ids = DEFAULT_LEVEL_IDS.duplicate()

	var report: Dictionary = {"status": "PASS", "levels": []}
	for level_id: int in level_ids:
		var path: String = "res://content/levels/level_%03d.json" % level_id
		var loaded: Dictionary = LevelLoader.read_file(path)
		if not bool(loaded.get("ok", false)):
			report.levels.append({
				"level_id": "level_%03d" % level_id,
				"status": "FAIL",
				"reason": str(loaded.get("error", "LEVEL_LOAD_FAILED"))
			})
			report.status = "FAIL"
			continue

		var state: GameState = loaded.get("state") as GameState
		if state == null or state.circuit.is_empty():
			report.levels.append({
				"level_id": "level_%03d" % level_id,
				"status": "FAIL",
				"reason": "CIRCUIT_REQUIRED"
			})
			report.status = "FAIL"
			continue

		var result: Dictionary = CircuitSolver.solve(state, max_states, timeout_ms)
		report.levels.append({"level_id": state.level_id, "solver": result})
		var result_status: String = str(result.get("status", "FAIL"))
		if result_status == "UNKNOWN":
			if report.status == "PASS":
				report.status = "UNKNOWN"
		elif result_status != "SOLVABLE":
			report.status = "FAIL"

	print(JSON.stringify(report))
	if report.status == "PASS":
		quit(0)
	elif report.status == "UNKNOWN":
		quit(2)
	else:
		quit(1)


func _finish(status: String, reason: String, exit_code: int) -> void:
	print(JSON.stringify({"status": status, "reason": reason}))
	quit(exit_code)
