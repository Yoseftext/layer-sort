"""Internal checkpointed Classic execution coordinator.

No CLI, device capability or permission is provided here. A future integration
must supply independently observed board data, bind it to the active session,
and hold the existing device lock. An uncertain action must never be retried.
"""
from __future__ import annotations

import time
from typing import Any, Callable


def run(plan: dict[str, Any], observe: Callable[[], dict[str, Any]],
        move: Callable[[int, int], dict[str, Any]], *,
        pause: Callable[[float], None] = time.sleep, interval: float = 0.5,
        max_moves: int | None = None) -> dict[str, Any]:
    """Execute only after matching the actual board; stop on all uncertainty.

    observe returns {"status":"PASS","tubes_bottom_to_top": [...]}; PASS must
    come from an independently validated current observation, never from plan
    data. move returns {"status":"PASS","input_dispatched":True} only for
    dispatched input, not proof of a valid game move. No implicit retries.
    """
    if (not isinstance(plan, dict) or plan.get("status") != "PLANNED" or
        plan.get("execution") != "NOT_EXECUTED" or
        not isinstance(plan.get("moves"), list) or len(plan["moves"]) > 30 or
        isinstance(interval, bool) or not isinstance(interval, (int, float)) or
        not 0.5 <= interval <= 5.0):
        raise ValueError("Invalid plan or interval")
    if max_moves is not None and (type(max_moves) is not int or not 1 <= max_moves <= 30):
        raise ValueError("Invalid move limit")
    expected = plan.get("initial_tubes_bottom_to_top")
    if not isinstance(expected, list):
        raise ValueError("Missing initial state")
    # Recompute transitions before input: do not trust a supplied plan blindly.
    if (not 2 <= len(expected) <= 12 or any(
        not isinstance(t, list) or len(t) > 4 or any(type(x) is not int or x < 0 or x >= 64 for x in t)
        for t in expected
    )):
        raise ValueError("Invalid initial board")
    state = [t[:] for t in expected]
    for step in plan["moves"]:
        if (not isinstance(step, dict) or type(step.get("source")) is not int or
            type(step.get("destination")) is not int or
            not 0 <= step["source"] < len(expected) or
            not 0 <= step["destination"] < len(expected) or
            step["source"] == step["destination"] or
            not isinstance(step.get("expected_tubes_bottom_to_top"), list) or
            len(step["expected_tubes_bottom_to_top"]) != len(expected)):
            raise ValueError("Invalid plan step")
        src, dst = state[step["source"]], state[step["destination"]]
        if not src or len(dst) >= 4 or (dst and dst[-1] != src[-1]):
            raise ValueError("Illegal plan move")
        colour = src[-1]
        moved = 0
        while src and src[-1] == colour and len(dst) < 4:
            dst.append(src.pop())
            moved += 1
        board = step["expected_tubes_bottom_to_top"]
        if (type(step.get("layers_moved")) is not int or step["layers_moved"] != moved or
            any(not isinstance(t, list) or any(type(x) is not int for x in t) for t in board) or
            board != state):
            raise ValueError("Invalid expected checkpoint")
    if not any(state) or not all(not t or (len(t) == 4 and len(set(t)) == 1) for t in state):
        raise ValueError("Plan does not end in a completed board")

    def verified(expected_board):
        result = observe()
        board = result.get("tubes_bottom_to_top") if isinstance(result, dict) else None
        return (isinstance(result, dict) and result.get("status") == "PASS" and
                isinstance(board, list) and all(
                    isinstance(t, list) and all(type(x) is int for x in t) for t in board
                ) and board == expected_board)

    completed = 0
    try:
        if not verified(expected):
            return {"status": "UNKNOWN", "completed": 0, "reason": "initial observation missing or different"}
        for step in plan["moves"][:max_moves]:
            result = move(step["source"], step["destination"])
            if not isinstance(result, dict) or result.get("status") != "PASS" or result.get("input_dispatched") is not True:
                return {"status": "UNKNOWN", "completed": completed, "reason": "input outcome uncertain; do not retry"}
            pause(interval)
            if not verified(step["expected_tubes_bottom_to_top"]):
                return {"status": "UNKNOWN", "completed": completed, "reason": "checkpoint missing or different; do not retry"}
            completed += 1
    except Exception:
        return {"status": "UNKNOWN", "completed": completed, "reason": "execution or observation interrupted; do not retry"}
    return {"status": "PASS", "completed": completed, "plan_complete": completed == len(plan["moves"]),
            "basis": "caller-provided verified observations"}
