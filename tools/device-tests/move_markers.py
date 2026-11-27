"""Correlate a game marker with a pre-input log snapshot, offline.

Caller must establish process identity and buffer continuity. This helper does
not capture logs, verify board state, or control the device.
"""
import re

MARKER = re.compile(r"\bLAYER_SORT_G2_(MOVE|REJECT|UNDO|RESTART|WIN|READY)\b(?:\s+(.*?))?\s*$")
MOVE = re.compile(r"(\d+)\s+(\d+)\s+(\d+)")


def verify_delta(before: str, after: str, source: int, destination: int, moved: int):
    if (not isinstance(before, str) or not isinstance(after, str) or
        any(type(x) is not int for x in (source, destination, moved)) or
        source < 0 or destination < 0 or source == destination or not 1 <= moved <= 4):
        raise ValueError("Invalid input")
    if not before or not after.startswith(before) or not before.endswith("\n"):
        return {"status": "UNKNOWN", "reason": "log buffer continuity not established"}
    events = []
    for line in after[len(before):].splitlines():
        match = MARKER.search(line)
        if match:
            events.append((match.group(1), match.group(2) or ""))
    if not events:
        return {"status": "UNKNOWN", "reason": "no new marker"}
    name, data = events[0]
    match = MOVE.fullmatch(data)
    if name != "MOVE" or not match or tuple(map(int, match.groups())) != (source, destination, moved):
        return {"status": "UNKNOWN", "reason": "unexpected marker"}
    if any(name != "WIN" for name, _ in events[1:]) or sum(name == "WIN" for name, _ in events[1:]) > 1:
        return {"status": "UNKNOWN", "reason": "unexpected subsequent game marker"}
    return {"status": "MATCH", "won_marker": bool(events[1:]),
            "board_verified": False, "input_correlated_by_caller": False}
