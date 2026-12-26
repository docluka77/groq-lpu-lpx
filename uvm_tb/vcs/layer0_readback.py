"""Audit layer-0 Wq partial dots from both large-model prog_cluster suites.

The RTL evidence ends at the 128-bit READBACKs. Integer K reductions, per-
overlay rescaling, overlay summation and comparison to A @ W.T are host work.
The inputs are raw embeddings, without RMSNorm, bias or subsequent layers.
"""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import shlex

import numpy as np

if __package__:
    from .layer0_inputs import CASES, unpack
else:
    from layer0_inputs import CASES, unpack


# tests.tsv order within each build, with the exclusive end of each K range.
SUITES = (
    (("stories15M.bin", 9901, "stories15m_l0_wq_d288", 288),
     ("stories110M.bin", 9902, "stories110m_l0_wq_d768", 768),
     ("qwen2.5-0.5b", 9903, "qwen05b_l0_wq_d896", 896),
     ("qwen2.5-1.5b", 9904, "qwen15b_l0_wq_d1024slice", 1024)),
    (("qwen2.5-3b", 9971, "qwen3b_l0_wq_ov0", 1024),
     ("qwen2.5-3b", 9972, "qwen3b_l0_wq_ov1", 2048),
     ("qwen2.5-7b", 9973, "qwen7b_l0_wq_ov0", 1024),
     ("qwen2.5-7b", 9974, "qwen7b_l0_wq_ov1", 2048),
     ("qwen2.5-7b", 9975, "qwen7b_l0_wq_ov2", 3072),
     ("qwen2.5-7b", 9976, "qwen7b_l0_wq_ov3", 3584)),
)
READBACK = re.compile(r"READBACK cyc=([0-9]+) chip=([0-7]) data=([0-9a-fA-F]{32})")
GOLD = re.compile(r"([0-9]+) ([0-7]) ([0-9a-fA-F]{32})")
PASS = re.compile(r"UVM_INFO .*?\[NEW_UVM_PASS\] imem=(\d+) sram=(\d+) cycles=(\d+) "
                  r"readbacks=(\d+) crc_recovered=(\d+)")


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def schedule(imem, bursts):
    """Independently expand slice 0/3 NOPs from loaded 144-bit instructions.

    Only these two slices use a linear program of idle, SEND or ACC_BYTE,
    and HALT in these fixtures. Unsupported encodings fail closed.
    """
    programs = {(chip, sl): [] for chip in range(8) for sl in (0, 3)}
    for row in imem:
        require(re.fullmatch(r"[0-7] [0-7] [0-9]+ [0-9a-fA-F]{36}", row), "IMEM format")
        c, s, pc, word = row.split()
        key = int(c), int(s)
        if key in programs:
            require(int(pc) == len(programs[key]) < 1024, f"IMEM order {key}")
            programs[key].append(int(word, 16))

    times = None
    stop = None
    for (chip, sl), program in programs.items():
        events = []
        cycle = 0
        require(program and (program[-1] >> 136) & 15 == 6, f"missing HALT chip={chip} sl={sl}")
        for pc, ins in enumerate(program):
            control = (ins >> 136) & 15
            ops = (ins >> 116) & 0xfffff
            imm = (ins >> 16) & 0xffff
            require(ins >> 140 == sl, "IMEM target slice")
            if not ops:
                require(control in (0, 1) or (control == 6 and pc == len(program)-1),
                        "unexpected control or early HALT")
                if control == 1:
                    cycle += (ins >> 72) & 0xffff
            else:
                require(control == 0, "unexpected control on functional instruction")
                src = (ins >> 107) & 31
                if sl == 0:  # NIM SEND to next chip, MEM_E write +12, read +13, tap +15
                    require(ops == 1 and src == 19 and imm == (chip+1) % 8, "NIM route")
                    events.append(cycle + 15)
                else:  # VXM W0 W1 W2 E0 E1 E2, then four cycles to NIM
                    p = len(events) % 6
                    expected = 0x100 | (p % 3 << 5) | (p // 3 << 9) | ((p != 0) << 10)
                    require(ops == 0x900 and (ins >> 112) & 15 == 7 and src == 17 and
                            (ins >> 96) & 63 == 7 and imm == expected, "VXM ACC_BYTE plane")
                    events.append(cycle + 19)
            cycle += 1
        if times is None:
            times, stop = events, cycle
        require(times == events and stop == cycle, f"inconsistent schedule chip={chip} sl={sl}")
    require(len(times) == bursts * 6 and times[-1] < stop <= 40000, "schedule length")
    for i, t in enumerate(times):
        require(t == times[i-i % 6] + i % 6, "plane issue interval")
    return times, stop


def receipts(log, gold, times, counts, seed, tag):
    """Check run identity and exact event order. Return bytes only from RTL."""
    lines = log.splitlines()
    argv = shlex.split(lines[0]) if lines else []
    require(argv and Path(argv[0]).name == "simv", "missing simv command")
    for key, value in (("UVM_TESTNAME", "prog_test"), ("ntb_random_seed", str(seed)),
                       ("MODE_DIR", str(Path(argv[0]).parent / tag))):
        args = [x for x in argv if x.startswith(f"+{key}=")]
        require(args == [f"+{key}={value}"], f"wrong {key}")
    require(not any(x.startswith("+INJECT_CRC") for x in argv), "unexpected CRC injection")
    for key in ("ERROR", "FATAL"):
        statuses = [s.strip() for s in lines if s.lstrip().startswith(f"UVM_{key}")]
        require(len(statuses) == 1 and re.fullmatch(rf"UVM_{key}\s*:\s*0", statuses[0]),
                f"bad UVM_{key} summary")
    require(not re.search(r"^\s*(?:Error-|Fatal-|Assertion .*?\bfailed\b)", log, re.M | re.I),
            "simulator error")
    passes = [i for i, line in enumerate(lines) if line.startswith("UVM_INFO ")
              and "[NEW_UVM_PASS]" in line]
    require(len(passes) == 1, "missing or duplicate pass marker")
    match = PASS.fullmatch(lines[passes[0]].strip())
    require(match and tuple(map(int, match.groups())) == (*counts, 8*len(times), 0),
            "pass counters")
    require(len(gold) == 8*len(times), "expected readback count")
    data = bytearray()
    n = 0
    for i, line in enumerate(lines):
        if "READBACK" not in line:
            continue
        require(n < len(gold) and i < passes[0], "unexpected extra readback")
        rtl, exp = READBACK.fullmatch(line), GOLD.fullmatch(gold[n])
        require(rtl and exp, f"invalid readback format event={n}")
        for record in (rtl, exp):
            require((int(record[1]), int(record[2])) == (times[n//8], n % 8),
                    f"wrong readback time or destination event={n}")
        word = bytes.fromhex(rtl[3])
        require(word == bytes.fromhex(exp[3]), f"readback mismatch event={n}")
        data.extend(word[::-1])  # rightmost printed byte is lane 0
        n += 1
    require(n == len(gold), "missing readbacks")
    return data


def quantize(x):
    x = x.astype(np.float64)
    peak = np.maximum(np.max(np.abs(x), axis=1), 1e-8)
    return np.clip(np.rint(x * 127 / peak[:, None]), -127, 127).astype(np.int64), peak / 127


def reconstruct(data, w, a):
    """w and a are signed INT8 values stored in int64 for exact arithmetic."""
    rows, k = w.shape
    require(a.shape == (4, k) and rows % 64 == 0 and k > 0, "invalid projection shape")
    tiles = ((k+63)//64) * (rows//64)
    # K tile, C tile, embedding, W/E, low/middle/high byte, destination, lane.
    planes = np.frombuffer(data, dtype=np.uint8).astype(np.int64).reshape(tiles, 4, 2, 3, 8, 16)
    raw = planes[:, :, :, 0] | (planes[:, :, :, 1] << 8) | (planes[:, :, :, 2] << 16)
    # Only bits 23:0 reach this tap. One cleared 16-term INT8 dot always
    # fits, so its signed value is unique. This cannot check INT32 bits 31:24.
    dots = (raw ^ 0x800000) - 0x800000
    y = np.zeros((4, rows), dtype=np.int64)
    for tile in range(tiles):
        kt, ct = divmod(tile, rows//64)
        for side in range(2):
            for src in range(8):
                col = ct*64 + side*32 + (src//4)*16
                start = kt*64 + (src % 4)*16
                # Slices naturally shorten or become empty in a zero-padded tail.
                ks = slice(start, start+16)
                ref = a[:, ks] @ w[col:col+16, ks].T
                got = dots[tile, :, side, (src+1) % 8, :]
                if not np.array_equal(got, ref):
                    user, lane = np.argwhere(got != ref)[0]
                    raise ValueError(f"partial dot mismatch tile={tile} side={side} src={src} "
                                     f"user={user} lane={lane} got={got[user,lane]} "
                                     f"expected={ref[user,lane]}")
                y[:, col:col+16] += got
    require(np.array_equal(y, a @ w.T), "full INT64 projection mismatch")
    return y


def accuracy(w, a, y):
    ref = a.astype(np.float64) @ w.astype(np.float64).T
    error = ref - y
    den = np.linalg.norm(y) * np.linalg.norm(ref)
    ratio = max(1e-12, np.mean(ref**2)) / max(1e-12, np.mean(error**2))
    return dict(cosine=float(np.sum(ref*y) / max(1e-12, den)),
                sqnr_db=float(10*np.log10(ratio)), max_abs_error=float(np.max(np.abs(error))),
                dequant_f64_sha256=sha256(y.astype("<f8").tobytes()).hexdigest())


def overlay(build, number, seed, tag, w, a):
    directory = build / tag
    log = (build / f"{number:02d}_prog_test_{seed}" / "sim.log").read_bytes()
    imem = (directory / "imem_load.txt").read_bytes()
    sram = (directory / "sram_init.txt").read_bytes()
    expected = (directory / "expected_readback.txt").read_bytes()
    stats = json.loads((directory / "compile_report.json").read_bytes())["stats"]
    rows, k = w.shape
    tiles = ((k+63)//64) * (rows//64)
    lines = imem.decode("ascii").splitlines()
    times, stop = schedule(lines, 4*tiles)
    params = dict(name=tag, tiles=tiles, ii_planes=1, use_dual_mxm=True, total_cycles=stop,
                  expected_commit_events=8*len(times))
    require(all(stats[key] == value for key, value in params.items()), "compile metadata")
    counts = len(lines), len(sram.splitlines()), stop
    data = receipts(log.decode(), expected.decode("ascii").splitlines(), times, counts, seed, tag)
    wq, sw = quantize(w)
    aq, sa = quantize(a)
    result = reconstruct(data, wq, aq)
    y = result.astype(np.float64) * sa[:, None] * sw[None, :]
    report = dict(tag=tag, seed=seed, cycles=stop, readbacks=len(times)*8,
                  first_cycle=times[0], last_cycle=times[-1], partial_dots=len(data)//3,
                  int64_outputs=result.size, int64_sha256=sha256(result.astype("<i8").tobytes()).hexdigest(),
                  imem_sha256=sha256(imem).hexdigest(), sram_sha256=sha256(sram).hexdigest(),
                  expected_sha256=sha256(expected).hexdigest(), sim_log_sha256=sha256(log).hexdigest(),
                  **accuracy(w, a, y))
    return y, report


def audit(inputs, digest, small, large):
    models = {}
    totals = dict(overlays=0, readbacks=0, partial_dots=0, int64_outputs=0, outputs=0)
    for name, (width, rows, k, first) in CASES.items():
        w, a, shape = unpack(inputs, name, digest)
        require(w.shape == (rows, k) and a.shape == (4, k) and shape == (width, width),
                f"{name} shape")
        y = np.zeros((4, rows), dtype=np.float64)
        reports = []
        start = 0
        for build, tests in zip((small, large), SUITES):
            for number, (model, seed, tag, end) in enumerate(tests, 1):
                if model != name:
                    continue
                require(start < end <= k, f"{tag} bounds")
                try:
                    part, report = overlay(build, number, seed, tag, w[:, start:end], a[:, start:end])
                except ValueError as error:
                    raise ValueError(f"{tag}: {error}") from error
                # Each overlay has its own scale pair. Never apply a single
                # scale to an integer sum across separately quantized overlays.
                y += part
                reports.append(dict(k_range=[start, end], **report))
                totals["overlays"] += 1
                for key in ("readbacks", "partial_dots", "int64_outputs"):
                    totals[key] += report[key]
                start = end
        require(start == k, f"{name} incomplete K")
        totals["outputs"] += y.size
        models[name] = dict(full_k=k == width, weight_shape=list(w.shape), full_layer_shape=list(shape),
                            embedding_range=[first, first+4], overlays=reports, **accuracy(w, a, y))
    require(totals["overlays"] == sum(map(len, SUITES)), "incomplete suites")
    return dict(input_sha256=digest, models=models, totals=totals,
                rtl="READBACK 3x8 bits per 16-term INT8 dot, including padding",
                host="INT64 reductions per overlay, FP64 rescale and sum, raw embedding @ Wq.T reference")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path)
    parser.add_argument("sha256")
    parser.add_argument("llm_largemodel_vcs", type=Path)
    parser.add_argument("llm_largemodel_3b7b", type=Path)
    args = parser.parse_args()
    result = audit(args.inputs, args.sha256, args.llm_largemodel_vcs, args.llm_largemodel_3b7b)
    print(json.dumps(result, indent=2, allow_nan=False))
