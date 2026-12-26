#!/usr/bin/env python3
"""Check the registered mode-5 ports. No DPI code or RTL implementation imports."""
import collections
import json
import math
import struct
import sys
from pathlib import Path


def scale(code):
    # This interface uses magnitudes, and NaN affects FP32 and status only.
    e, f = divmod(code & 127, 8)
    if e == 0:
        return f / 512.0, -6
    return math.ldexp(1 + f / 8.0, e - 7), e - 7


def expected(i):
    section, pair = divmod(i, 65536)
    a, b = divmod(pair, 256)
    left, ex = scale(a)
    right, ey = scale(b)
    exception = int((a & 127) == 127 or (b & 127) == 127)
    skip = int(section in (0, 3) and (left == 0 or right == 0))
    # E2M1 +/-6 times 6 for 32 terms, or a single +/-0.5 times 0.5.
    # Values on the DOT ports are in units of one quarter. All intermediates
    # here are short binary rationals and exactly representable in binary64.
    q2 = (4608, -4608, 1, -1)[section]
    exact = q2 * left * right
    exponent = ex + ey
    first = math.floor(math.ldexp(exact, -exponent))
    scaled = math.ldexp(first, exponent)
    if section < 2 and scaled != exact:
        raise ValueError("unexpected precision loss in exact test vectors")
    raw = math.trunc(math.ldexp(first, min(7, max(-7, exponent))))
    fp = 0x7fc00000 if exception else struct.unpack(">I", struct.pack(">f", scaled))[0]
    return raw, raw, fp, exception, skip, 32 if skip else (31 if section >= 2 else 0)


def check(trace):
    mismatches = collections.Counter()
    examples = {}
    samples = {}
    total = failures = outside_subnormal = 0
    with trace.open() as src:
        for i, line in enumerate(src):
            idx, raw, acc, fp, nan, skip, zeros = line.split()
            if int(idx) != i or i >= 4 * 65536:
                raise ValueError(f"trace order or length at {i}")
            got = (int(raw), int(acc), int(fp, 16), int(nan), int(skip), int(zeros))
            ref = expected(i)
            total += 1
            a, b = (i >> 8) & 255, i & 255
            if i in (0x0138, 0x3801, 0x0101, 0x0181, 0x007f, 0x7fff, 0x10138, 0x30138):
                samples[f"{i:05x}"] = dict(actual=got, expected=ref)
            if got == ref:
                continue
            failures += 1
            if not (0 < (a & 127) < 8 or 0 < (b & 127) < 8):
                outside_subnormal += 1
            for name, x, y in zip(("raw", "acc", "fp32", "exception", "skip", "zeros"), got, ref):
                if x != y:
                    mismatches[name] += 1
                    examples.setdefault(name, dict(vector=i, actual=x, expected=y))
    if total != 4 * 65536:
        raise ValueError(f"incomplete trace: {total}")
    print(json.dumps(dict(vectors=total, failures=failures, outside_subnormal=outside_subnormal,
                          errors=mismatches, first=examples, samples=samples), indent=2))
    return int(failures != 0)


if __name__ == "__main__":
    sys.exit(check(Path(sys.argv[1])))
