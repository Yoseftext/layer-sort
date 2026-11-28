#!/usr/bin/env python3
"""Offline Classic move plan and checkpoints. Never interacts with a phone.

Input must describe the current observed board, bottom to top. A plan is not
proof that a screenshot was interpreted correctly or that a move happened.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import re
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("verify_campaign", ROOT / "tools/content/verify_campaign.py")
_solver = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(_solver)


def plan(board, state_budget=30000):
    if not isinstance(board, dict) or board.get("mechanics") != []:
        raise ValueError("Classic board with empty mechanics is required")
    if type(board.get("capacity")) is not int or board["capacity"] != 4:
        raise ValueError("Only capacity 4 is supported")
    tubes = board.get("tubes_bottom_to_top")
    if not isinstance(tubes, list) or not 2 <= len(tubes) <= 12:
        raise ValueError("Expected 2 to 12 tubes")
    if type(state_budget) is not int or not 1 <= state_budget <= 30000:
        raise ValueError("Invalid state budget")
    for tube in tubes:
        if not isinstance(tube, list) or len(tube) > 4:
            raise ValueError("Invalid tube")
        if any(type(colour) is not int or not 0 <= colour < 64 for colour in tube):
            raise ValueError("Invalid colour")
    counts = {}
    for tube in tubes:
        for colour in tube:
            counts[colour] = counts.get(colour, 0) + 1
    if not counts or any(count != 4 for count in counts.values()):
        raise ValueError("Each colour must have exactly 4 layers")
    initial = [list(tube) for tube in tubes]
    solved = _solver.solve(initial, limit=state_budget)
    state = [tube[:] for tube in initial]
    steps = []
    for source, destination in solved["solution"]:
        src, dst = state[source], state[destination]
        if source == destination or not src or len(dst) >= 4 or (dst and dst[-1] != src[-1]):
            raise RuntimeError("Solver produced invalid transition")
        colour = src[-1]
        moved = 0
        while src and src[-1] == colour and len(dst) < 4:
            dst.append(src.pop())
            moved += 1
        steps.append({"source": source, "destination": destination, "layers_moved": moved,
                      "expected_tubes_bottom_to_top": [tube[:] for tube in state]})
    if not all(not t or (len(t) == 4 and len(set(t)) == 1) for t in state):
        raise RuntimeError("Solver plan did not end in a won state")
    return {"status": "PLANNED", "execution": "NOT_EXECUTED",
            "observation_verified": False, "initial_tubes_bottom_to_top": initial,
            "states_seen": solved["expanded"], "moves": steps}


def parse_inline(value):
    """Parse bottom-to-top single-digit colors; x represents an empty tube."""
    if not isinstance(value, str) or not re.fullmatch(r"(?:[0-9]{1,4}|x)(?:_(?:[0-9]{1,4}|x)){1,11}", value):
        raise ValueError("Invalid inline board")
    return {"mechanics": [], "capacity": 4, "tubes_bottom_to_top": [
        [] if tube == "x" else [int(colour) for colour in tube]
        for tube in value.split("_")
    ]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("board", help="JSON board path, or inline tubes when --inline is set")
    parser.add_argument("--inline", action="store_true", help="bottom-to-top digits separated by _, x is empty")
    parser.add_argument("--state-budget", type=int, default=30000)
    args = parser.parse_args()
    try:
        if args.inline:
            result = plan(parse_inline(args.board), args.state_budget)
        else:
            with open(args.board, encoding="utf-8") as source:
                result = plan(json.load(source), args.state_budget)
    except (ValueError, OSError, RuntimeError, RecursionError) as exc:
        print(json.dumps({"status": "UNKNOWN", "execution": "NOT_EXECUTED", "reason": str(exc)}))
        return 2
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
