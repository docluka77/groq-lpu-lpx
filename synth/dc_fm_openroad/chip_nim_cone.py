"""Trace the ICU enable cone on a one-superlane flat ASAP7 gate export.

A structural connection need not be sensitizable. The optional directed
timing report is bound to this netlist and classified separately.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re


CELL = re.compile(rb"^  (\w+)_ASAP7_75t_R (\w+) \((.*?)\n  \);", re.S | re.M)
PIN = re.compile(rb"\.(\w+)\(([^()]+)\)")
ROOT = b"effective_icu_en"
PREFIX = b"\\gen_superlane[0]."


def reachable(nets, upstream, primary):
    todo = list(nets)
    seen = set()
    while todo:
        net = todo.pop()
        if net in seen:
            continue
        seen.add(net)
        if net in upstream:
            todo.extend(upstream[net])
        elif net.split(b"[")[0] not in primary and net not in (b"1'h0", b"1'h1"):
            raise ValueError(f"Missing driver for {net!r}")
    return seen


def trace(netlist, sta=None):
    data = netlist.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if sta and (sta / "inputs.log").read_text().splitlines()[4].split()[0] != digest:
        raise ValueError("Timing reports refer to another netlist")
    primary = set(re.findall(rb"^  input (?:\[\d+:0\] )?(\w+);", data, re.M))
    upstream, registers, stream, crc = {}, {}, {}, {}
    sid = {PREFIX + b"u_lpu_core.nim_stream_in_data [%d]" % b: b for b in range(128)}
    tx = {PREFIX + b"tx_crc_sl [%d]" % b: b for b in range(8)}
    for match in CELL.finditer(data):
        kind, inst, body = match.groups()
        pins = dict(PIN.findall(body))
        ff = kind.startswith(b"DFF")
        out = pins.pop(b"QN" if ff else b"Y")
        if out in upstream:
            raise ValueError(f"Multiple drivers for {out!r}")
        upstream[out] = () if ff else tuple(pins.values())
        if ff:
            registers[out] = inst, pins[b"D"]
        if out in sid:
            stream[sid[out]] = (out, inst)
        if out in tx:
            if not kind.startswith(b"INV"):
                raise ValueError("Expected inverted QN for TX CRC")
            crc[tx[out]] = pins[b"A"]
    if (len(upstream) != data.count(b"_ASAP7_75t_R ") or ROOT not in upstream
            or len(stream) != 128 or len(crc) != 8 or len(set(crc.values())) != 8):
        raise ValueError("Incomplete cell scan or missing ICU, stream or TX CRC signals")
    inputs = sorted(b for b, (net, _) in stream.items()
                    if ROOT in reachable([net], upstream, primary))
    captures = {}
    for bit, net in sorted(crc.items()):
        cell, d = registers[net]
        cone = reachable([d], upstream, primary)
        captures[bit] = dict(cell=cell.decode(), via_icu=ROOT in cone,
                             stream_bits=sorted(b for b, (src, _) in stream.items() if src in cone))
    result = dict(mapped_sha256=digest, gates=len(upstream), stream_bits_from_icu=inputs,
                  tx_crc=captures)
    if sta:
        observed = {}
        for corner in ("tt", "ss"):
            text = (sta / f"{corner}_icu.rpt").read_text()
            for line in ("Path Type: max", "Path Group: core", f"Corner: {corner}"):
                if text.splitlines().count(line) != 1:
                    raise ValueError(f"Expected {line}")
            start, = re.findall(r"^Startpoint: (\S+)", text, re.M)
            end, = re.findall(r"^Endpoint: (\S+)", text, re.M)
            slack, = re.findall(r"^\s*([-\d.]+)\s+slack \(", text, re.M)
            nodes = set(re.findall(r"\s[\^v] (\w+)/Y ", text))
            observed[corner] = dict(start=start, end=end, slack_ps=float(slack),
                                    stream_bits=sorted(i for i, (_, c) in stream.items()
                                                       if c.decode() in nodes),
                                    crc_bit=next((b for b, v in captures.items()
                                                  if end == v["cell"]), None))
        result["directed_icu"] = observed
    return result


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("netlist", type=Path)
    ap.add_argument("--sta", type=Path)
    print(json.dumps(trace(**vars(ap.parse_args())), indent=2))
