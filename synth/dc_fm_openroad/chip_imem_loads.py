"""Measure loads on the named, non-inverted PC buses of the LPX mapped top."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re

from chip_fanout import roots
from chip_pc_paths import pc_registers


def inspect(path):
    registers = pc_registers(path)
    anchors = roots(path)
    data = path.read_bytes()
    # Only count cell input pins directly on each named positive PC net.
    # Downstream fanout of an inverter or decoder is a separate load.
    pins = re.findall(rb'\.(\w+)\(\\gen_superlane\[0\]\.pc_sl \[(\d+)\]\)', data)
    driven = Counter(int(i) for pin, i in pins if pin == b'Y')
    loads = Counter(int(i) for pin, i in pins if pin != b'Y')
    if driven != Counter(range(128)) or set(loads) != set(driven):
        raise ValueError("Expected all 128 driven, loaded PC bits")
    rows = set(re.findall(rb'\.gen_fetch\[(\d+)\]\.row_hit \[(\d+)\]', data))
    expected = {(str(s).encode(), str(a).encode()) for s in range(8) for a in range(8)}
    if rows and rows != expected:
        raise ValueError("Partial row-enable coverage")
    return dict(mapped_sha256=hashlib.sha256(data).hexdigest(),
                fanout_anchors=len(anchors), row_bits=len(rows),
                pc_loads=[loads[i] for i in range(128)], launch_bits=registers)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mapped", type=Path)
    print(json.dumps(inspect(parser.parse_args().mapped), indent=2))
