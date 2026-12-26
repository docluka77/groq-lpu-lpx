"""Select data nets in the INT8 product fan-in and MBIST / ICU fan-out."""
from collections import Counter, defaultdict
import re

from chip_bank_select import CELL, PIN
from chip_mxm_paths import PRODUCT


def cone(start, adj):
    visited = set()
    todo = list(start)
    while todo:
        key = todo.pop()
        if key not in visited:
            todo.extend(adj.get(key, ()))
            visited.add(key)
    return visited


def data_inputs(blob):
    """Only declared primary data pins, never clocks, resets or scan mode."""
    found = set()
    for high, name in re.findall(rb"^  input (?:\[(\d+):0\] )?(\w+);", blob, re.M):
        if name in (b"clk", b"s_axis_aclk", b"rst_n", b"s_axis_aresetn", b"scan_mode_i"):
            continue
        if high:
            found.update(name + b"[%d]" % i for i in range(int(high) + 1))
        else:
            found.add(name)
    return found


def select(blob, minimum, row_cells=(), all_data=False):
    row_cells = {cell.encode() for cell in row_cells}
    captures = {}
    downstream = defaultdict(list)
    upstream = {}
    count = Counter()
    products = set()
    registers = set()
    skip = set()
    for match in CELL.finditer(blob):
        kind, inst, body = match.groups()
        pins = dict(PIN.findall(body))
        if kind.startswith(b'DFF'):
            if inst in row_cells:
                captures[inst] = pins[b'D']
            if PRODUCT.search(body):
                products.add(pins[b'D'])
            skip.update(n for p, n in pins.items() if p not in (b'D', b'QN'))
            count[pins[b'D']] += 1
            if all_data:
                registers.add(pins[b'QN'])
            continue
        output = pins.pop(b'Y')
        if output in upstream:
            raise ValueError("Multiply driven logic")
        inputs = [n for n in pins.values() if b"'" not in n]
        upstream[output] = inputs
        for n in inputs:
            downstream[n].append(output)
            count[n] += 1
    for root in (b'csr_mbist_en', b'effective_icu_en'):
        if root not in upstream:
            raise ValueError("Missing control root")
    if len(products) != 8192:
        raise ValueError("Unexpected product bus")
    groups = dict(product=cone(products, upstream),
                  mbist=cone([b'csr_mbist_en'], downstream),
                  icu=cone([b'effective_icu_en'], downstream))
    if row_cells:
        if len(row_cells) != 64 or captures.keys() != row_cells:
            raise ValueError("Incomplete row input cone")
        groups["row"] = cone(captures.values(), upstream)
    if all_data:
        # Exclude literal ties, clocks and async set/reset.
        # The three synchronized reset roots are handled independently.
        registers.update(data_inputs(blob))
        groups["data"] = {n for n, sinks in count.items()
                          if sinks >= minimum and (n in upstream or n in registers)}
    return {net: (count[net], [g for g, nets in groups.items() if net in nets])
            for net in set.union(*groups.values()) - skip
            if count[net] >= minimum and (net in upstream or net in registers)}
