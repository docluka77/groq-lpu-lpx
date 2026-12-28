"""Audit exact named AIGER ports, then generate an inverted sum-D control."""
from pathlib import Path


def require(ok, msg):
    if not ok:
        raise ValueError(msg)


def tags(path):
    blob = path.read_bytes()
    stream = memoryview(blob)
    first, sep, rest = blob.partition(b"\n")
    mag, high, inputs, regs, outputs, gates = first.split()
    require(mag == b"aig" and sep and (int(inputs), int(regs), int(outputs)) == (442, 0, 269)
            and int(high) == 442 + int(gates), "unexpected AIG dimensions")
    fields = rest.split(b"\n", 269)
    require(len(fields) == 270 and all(x.isdigit() for x in fields[:-1]), "invalid output literals")
    pos = len(blob) - len(fields[-1])
    for _ in range(2 * int(gates)):
        while stream[pos] & 128:
            pos += 1
        pos += 1
    names = {"i": {}, "o": {}}
    for line in blob[pos:].decode().splitlines():
        if line == "c":
            break
        index, label = line.split()
        group, number = index[0], int(index[1:])
        require(number not in names[group] and label not in names[group].values(), "duplicate symbol")
        names[group][number] = label
    for group, count in (("i", 442), ("o", 269)):
        require(sorted(names[group]) == list(range(count)), "incomplete symbol table")
    return names, first, fields, blob[len(blob) - len(fields[-1]):pos]


def ports(widths):
    return {n if w == 1 else f"{n}[{i}]" for n, w in widths.items() for i in range(w)}


def partition(side, table, head, parts, logic):
    # Partition by symbol only. Keep every input and exactly the same ANDs.
    # No new cutpoints are used between the groups.
    cone = {f"successor[{i}]" for i in range(19, 57)}
    groups = {"tree": cone, "rest": set(table["o"].values()) - cone}
    for name, names in groups.items():
        outputs = [i for i in sorted(table["o"]) if table["o"][i] in names]
        require(len(outputs) == (38 if name == "tree" else 231), "partition size")
        fields = head.split()
        fields[4] = str(len(outputs)).encode()
        symbols = [f"i{i} {table['i'][i]}" for i in sorted(table["i"])]
        symbols.extend(f"o{i} {table['o'][old]}" for i, old in enumerate(outputs))
        tail = ("\n".join(symbols) + "\nc\n").encode()
        blob = b"\n".join([b" ".join(fields), *(parts[i] for i in outputs), logic + tail])
        side.with_name(f"{side.stem}_{name}.aig").write_bytes(blob)


def check(ref, gate, mutant):
    inputs = ports(dict(clk=1, rst_n=1, valid_i=1, mode_i=3, zero_skip_en_i=1, accum_en_i=1,
                        accum_clear_i=1, act_scale_e8m0_i=8, wt_scale_e8m0_i=8, act_stream_i=128,
                        wt_stream_i=128, present=161))
    outputs = ports(dict(valid_o=1, unaccum_dot_o=32, dot_accum_o=32, dot_fp32_o=32,
                         zero_skip_lanes_o=6, block_zero_skipped_o=1, nan_inf_flag_o=1, successor=164))
    order = None
    for path in (ref, gate):
        table, head, parts, logic = tags(path)
        require(order is None or table == order, "different AIGER bit order")
        order = table
        partition(path, table, head, parts, logic)
        require(set(table["i"].values()) == inputs and set(table["o"].values()) == outputs, "wrong interface")
    bit = next(i for i, v in table["o"].items() if v == "successor[19]")
    parts[bit] = str(int(parts[bit]) ^ 1).encode()
    mutant.write_bytes(b"\n".join([head, *parts]))
    require(tags(mutant)[0] == table, "mutation changed symbols")
    print("AIG_SYMBOLS_OK pi=442 po=269 fault=successor[19]")


if __name__ == "__main__":
    check(Path("ref.aig"), Path("gate.aig"), Path("mutant.aig"))
