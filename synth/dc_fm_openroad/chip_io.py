"""Verify both generations of the single-superlane ASAP7 chip interface."""
from hashlib import sha256
import re

KV = ("kv_in_ready_o", "kv_pending_o")


def kv_ports(header):
    """Read the non-ANSI module header shared by Yosys and OpenROAD exports."""
    top = re.search(rb"\bmodule\s+groq_lpu_chip_top\s*\(([^;]*)\)\s*;", header)
    if not top:
        raise ValueError("Missing or truncated chip port list")
    ports = [p.strip() for p in top[1].split(b",")]
    counts = [ports.count(name.encode()) for name in KV]
    if counts not in ([0, 0], [1, 1]):
        raise ValueError("Incomplete or duplicate KV handshake ports")
    return bool(counts[0])


def check_io_log(log, kv):
    lines = [line for line in log.splitlines() if line.startswith("ASAP7_IO")]
    expected = f"ASAP7_IO core_in=1607 core_out={753 if kv else 751} host_in=148 host_out=1"
    if lines != [expected]:
        raise ValueError("Unexpected I/O timing scope")


def check_output_sdc(sdc, kv):
    """Check write_sdc's per-bit output delays and pin loads, including AXIS."""
    delays, loads = set(), set()
    for row in sdc.replace("\\\n", " ").splitlines():
        row = row.strip()
        if not row or row.startswith("#"):
            continue
        if row.startswith("set_output_delay "):
            match = re.fullmatch(
                r"set_output_delay ([\d.]+) -clock \[get_clocks \{(\w+)\}\] "
                r"-add_delay \[get_ports \{([^}]+)\}\]", row)
            if not match:
                raise ValueError(f"Unexpected output constraint: {row}")
            delay, clock, port = match.groups()
            expected = (240, "host_clk") if port == "s_axis_tready" else (120, "core")
            if port in delays or (float(delay), clock) != expected:
                raise ValueError(f"Wrong or duplicate output delay on {port}")
            delays.add(port)
        elif row.startswith("set_load "):
            match = re.fullmatch(r"set_load -pin_load ([\d.]+) \[get_ports \{([^}]+)\}\]", row)
            if not match or float(match[1]) != 5 or match[2] in loads:
                raise ValueError(f"Wrong or duplicate load: {row}")
            loads.add(match[2])
        elif any(name in row for name in KV) or re.match(
                r"set_(?:multicycle_path|min_delay|max_delay|disable_timing)\b|set_false_path\b.* -to\b", row):
            raise ValueError(f"Unexpected chip timing exception: {row}")
    if (len(delays) != (754 if kv else 752) or delays != loads or "s_axis_tready" not in delays
            or delays.intersection(KV) != (set(KV) if kv else set())):
        raise ValueError("Output constraints disagree with chip interface")


def emit_kv_targets(mapped, replay_sdc):
    """Append to the common native/replay probes. Keep legacy targets unchanged."""
    kv = kv_ports(mapped[:262144])
    if replay_sdc is not None:
        check_output_sdc(replay_sdc.read_text(), kv)
    if not kv:
        return
    for port in KV:
        if mapped.count(b"\n  output " + port.encode() + b";") != 1:
            raise ValueError(f"Expected scalar output {port}")
    print("# KV_OUTPUTS " + sha256(mapped).hexdigest())
    print(r"""
foreach name {kv_in_ready_o kv_pending_o} {
    set endpoint [get_ports $name]
    if {[llength $endpoint] != 1} {error "Missing KV output $name"}
    foreach corner {tt ss} {
        foreach delay {max min} {
            report_checks -corner $corner -path_delay $delay -to $endpoint -digits 4 -no_line_splits > $work/${corner}_${delay}_${name}.rpt
        }
    }
}
""")


def check_map_io(log, sdc, targets, digest):
    markers = [line for line in targets.splitlines() if line.startswith("# KV_OUTPUTS")]
    if markers and markers != ["# KV_OUTPUTS " + digest]:
        raise ValueError("KV probes do not match mapped netlist")
    kv = bool(markers)
    check_io_log(log, kv)
    check_output_sdc(sdc, kv)
    return kv


def kv_paths(root, corner):
    """Require actual paths to both core outputs in both delay directions."""
    from check_chip_grt import single
    paths = {}
    for name in KV:
        for delay in ("max", "min"):
            path = root / f"{corner}_{delay}_{name}.rpt"
            if not path.is_file():
                raise ValueError(f"Missing {path.name}")
            text = path.read_text()
            if (single(r"^Endpoint: (.+)$", text) != f"{name} (output port clocked by core)"
                    or single(r"^Path Group: (\S+)", text) != "core"
                    or single(r"^Path Type: (\S+)", text) != delay
                    or single(r"^Corner: (\S+)", text) != corner
                    or "clock network delay (ideal)" not in text
                    or float(single(r"^\s*([-\d.]+)\s+[-\d.]+\s+output external delay$", text)) != -120):
                raise ValueError(f"Incorrect KV path in {path.name}")
            slack, status = single(r"^\s*([-\d.]+)\s+slack \((MET|VIOLATED)\)", text)
            paths[f"{name}_{delay}"] = dict(start=single(r"^Startpoint: (\S+)", text),
                                             end=name, slack_ps=float(slack), status=status)
    return paths
