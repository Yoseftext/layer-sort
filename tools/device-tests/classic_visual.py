"""Sample a calibrated Classic board from PNG bytes, without an AI model.

Coordinates and initial state must come from a current independent observation.
This helper does not capture images, authorize or execute moves, or detect UI.
Ambiguous samples are rejected; callers must not treat them as verified state.
"""
from __future__ import annotations

import io
import statistics
from PIL import Image


class ObservationError(ValueError):
    pass


def _samples(png: bytes, xs: list[int], ys: list[int]) -> list[list[tuple[int, int, int]]]:
    if (not isinstance(png, bytes) or len(png) > 16 * 1024 * 1024 or
        not png.startswith(b"\x89PNG\r\n\x1a\n") or
        not isinstance(xs, list) or not 2 <= len(xs) <= 12 or
        not isinstance(ys, list) or len(ys) != 4 or
        any(type(n) is not int for n in xs + ys)):
        raise ObservationError("Invalid image or sample coordinates")
    try:
        with Image.open(io.BytesIO(png)) as source:
            if source.format != "PNG" or source.size != (720, 1600):
                raise ObservationError("Unexpected screenshot dimensions")
            image = source.convert("RGB")
    except ObservationError:
        raise
    except Exception as exc:
        raise ObservationError("Cannot decode screenshot") from exc
    if any(not 1 <= x < image.width - 1 for x in xs) or any(not 1 <= y < image.height - 1 for y in ys):
        raise ObservationError("Sample outside screenshot")
    if len(set(xs)) != len(xs) or len(set(ys)) != 4:
        raise ObservationError("Duplicate sample coordinates")
    def median(x, y):
        points = [image.getpixel((x + dx, y + dy)) for dx in (-1, 0, 1) for dy in (-1, 0, 1)]
        return tuple(int(statistics.median(p[channel] for p in points)) for channel in range(3))
    return [[median(x, y) for y in ys] for x in xs]


def _distance(a, b):
    return sum((x-y)**2 for x,y in zip(a,b)) ** 0.5


def calibrate(png: bytes, board: list[list[int]], xs: list[int], ys: list[int]):
    """Bind samples to a previously observed board; empty slots are mandatory."""
    if (not isinstance(board, list) or len(board) != len(xs) or
        any(not isinstance(t, list) or len(t) > 4 or
            any(type(c) is not int or not 0 <= c <= 9 for c in t) for t in board)):
        raise ObservationError("Invalid Classic board")
    grid = _samples(png, xs, ys)
    groups = {}
    for index, tube in enumerate(board):
        for slot in range(4):
            label = tube[slot] if slot < len(tube) else None
            groups.setdefault(label, []).append(grid[index][slot])
    if None not in groups or len(groups) < 2:
        raise ObservationError("A visible empty slot and at least one color are required")
    palette = {label: tuple(int(statistics.median(v[c] for v in values)) for c in range(3))
               for label, values in groups.items()}
    if any(_distance(sample, palette[label]) > 40 for label, samples in groups.items() for sample in samples):
        raise ObservationError("Samples do not agree with the supplied initial board")
    labels = list(palette)
    if any(_distance(palette[a],palette[b]) < 80 for i,a in enumerate(labels) for b in labels[i+1:]):
        raise ObservationError("Colors are too similar to distinguish safely")
    if observe(png, xs, ys, palette) != board:
        raise ObservationError("Initial state could not be confirmed")
    return palette


def observe(png: bytes, xs: list[int], ys: list[int], palette: dict):
    grid = _samples(png, xs, ys)
    if not isinstance(palette, dict) or None not in palette or len(palette) < 2:
        raise ObservationError("Invalid palette")
    result = []
    for tube in grid:
        slots = []
        for sample in tube:
            ranked = sorted((_distance(sample, ref), index, label)
                            for index, (label, ref) in enumerate(palette.items()))
            if ranked[0][0] > 40 or ranked[1][0] - ranked[0][0] < 30:
                raise ObservationError("Ambiguous or unexpected sample")
            slots.append(ranked[0][2])
        first_empty = next((i for i, value in enumerate(slots) if value is None), 4)
        if any(value is not None for value in slots[first_empty:]):
            raise ObservationError("Non-contiguous layers")
        result.append(slots[:first_empty])
    return result
