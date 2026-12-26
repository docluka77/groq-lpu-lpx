#!/usr/bin/env python3
"""Validate one 4 x 16 Qwen trace, optionally comparing all six RTL columns.

The trace contains 8-bit probability codes and only the low byte of each
token ID. This checks the tree sampler, not full-vocabulary model execution.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
from typing import NamedTuple


PROMPTS, STEPS = 4, 16
ROWS = PROMPTS * STEPS
PARENTS = (0, 0, 0, 1, 1, 2, 3, 4)
VEC = re.compile(r"T[ \t]+([0-9a-fA-F]{6})" + r"[ \t]+([0-9a-fA-F]{16})" * 4 +
                 r"[ \t]+([0-9a-fA-F]{2})")
RTL = re.compile(r"([0-9a-fA-F]{2})[ \t]+([0-7])[ \t]+([1-4])[ \t]+([2-5])"
                 r"[ \t]+([1-4])[ \t]+([0-9a-fA-F]{10})")


class Vector(NamedTuple):
    parents: tuple[int, ...]
    q: bytes
    p: bytes
    u: bytes
    tokens: bytes
    bonus: int


class Output(NamedTuple):
    acc_mask: int
    best_leaf: int
    acc_len: int
    total_emitted: int
    kv_adv: int
    committed: int


def parse_vector(line: str) -> Vector:
    match = VEC.fullmatch(line.strip(" \t"))
    if not match:
        raise ValueError("expected T and hex widths 6/16/16/16/16/2")
    topology, *columns, bonus = match.groups()
    parents = tuple((int(topology, 16) >> (3 * i)) & 7 for i in range(8))
    if parents != PARENTS:
        raise ValueError(f"expected topology 8d1200, got {topology}")
    q, p, u, tokens = (bytes.fromhex(col)[::-1] for col in columns)
    if (q[0], p[0], u[0]) != (255, 255, 0) or 0 in q:
        raise ValueError("root must have q=p=255 and u=0, draft q must be nonzero")
    return Vector(parents, q, p, u, tokens, int(bonus, 16))


def predict(v: Vector) -> Output:
    """Test each candidate independently, walking toward the root."""
    paths = {0: (0,)}
    for candidate in range(1, 8):
        node = candidate
        reverse = []
        while node:
            # Since u <= 255, p >= q already implies acceptance here.
            # Equality is accepted, including the p=u=0 boundary.
            if v.u[node] * v.q[node] > 256 * v.p[node]:
                break
            reverse.append(node)
            node = v.parents[node]
        else:
            paths[candidate] = (0, *reversed(reverse))
    mask = sum(1 << i for i in paths)
    leaf = max(paths, key=lambda i: (len(paths[i]), v.p[i], -i))
    path = paths[leaf]
    depth = len(path)
    payload = bytes([v.tokens[i] for i in path] + [v.bonus])
    return Output(mask, leaf, depth, depth + 1, depth, int.from_bytes(payload, "little"))


def check_meta(meta, index: int, v: Vector, result: Output) -> None:
    if not isinstance(meta, dict):
        raise ValueError("metadata row must be an object")
    prompt, step = divmod(index, STEPS)
    required = {
        "prompt_idx": prompt, "step": step, "parents": list(v.parents),
        "q_probs": list(v.q), "p_probs": list(v.p), "u_rands": list(v.u),
        "best_leaf": result.best_leaf, "best_depth": result.acc_len,
        "rtl_total_emitted": result.total_emitted, "new_tokens_added": result.acc_len,
    }
    for key, expected in required.items():
        actual = meta.get(key)
        # Python treats False == 0 and 1.0 == 1. The trace must use integer codes.
        if (type(actual) is not type(expected) or actual != expected or
                (isinstance(actual, list) and any(type(x) is not int for x in actual))):
            raise ValueError(f"metadata {key}: expected {expected!r}, got {actual!r}")


def check_output(line: str, result: Output) -> None:
    match = RTL.fullmatch(line.strip(" \t"))
    if not match:
        raise ValueError("malformed RTL row or out-of-range field")
    actual = Output(*(int(field, base) for field, base in
                      zip(match.groups(), (16, 10, 10, 10, 10, 16))))
    for name, want, got in zip(Output._fields, result, actual):
        if want != got:
            width = {"acc_mask": "02x", "committed": "010x"}.get(name, "d")
            raise ValueError(f"RTL {name}: expected {want:{width}}, got {got:{width}}")


def verify(vectors: list[str], meta, rtl: list[str] | None = None) -> int:
    for name, rows in (("vectors", vectors), ("metadata", meta), ("RTL", rtl)):
        if name == "RTL" and rows is None:
            continue
        if not isinstance(rows, list) or len(rows) != ROWS:
            raise ValueError(f"{name} must contain exactly {ROWS} rows")

    previous_bonus = None
    new_tokens = 0
    for index, line in enumerate(vectors):
        try:
            v = parse_vector(line)
            if index % STEPS and v.tokens[0] != previous_bonus:
                raise ValueError("root token does not match the preceding bonus byte")
            result = predict(v)
            check_meta(meta[index], index, v, result)
            if rtl is not None:
                check_output(rtl[index], result)
            previous_bonus = v.bonus
            # Root is already in the prefix. Append the non-root path and bonus.
            new_tokens += result.acc_len
        except ValueError as error:
            raise ValueError(f"row {index+1}: {error}") from error
    return new_tokens


def unique_object(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError(f"duplicate metadata key {key!r}")
        obj[key] = value
    return obj


def read_rows(path: Path) -> list[str]:
    lines = path.read_text(encoding="ascii").split("\n")
    if lines[-1] == "":
        lines.pop()
    return lines


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("vec", type=Path, metavar="VEC")
    parser.add_argument("meta", type=Path, metavar="META")
    parser.add_argument("rtl", type=Path, nargs="?", metavar="RTL")
    args = parser.parse_args()
    try:
        vectors = read_rows(args.vec)
        meta = json.loads(args.meta.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
        rtl = read_rows(args.rtl) if args.rtl is not None else None
        total = verify(vectors, meta, rtl)
    except (OSError, ValueError) as error:
        parser.exit(1, f"SPEC_REPLAY_FAIL {error}\n")
    label = "SPEC_REPLAY_PASS" if rtl is not None else "SPEC_INPUT_PASS"
    print(f"{label} steps={ROWS} total_new_toks={total} mean_new_toks_per_step={total / ROWS:.3f}"
          f" rtl_fields_checked={6 * ROWS if rtl is not None else 0}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
