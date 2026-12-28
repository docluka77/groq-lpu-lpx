"""Build a complete, reset-preserving next-state comparison for the mapped DOT.

Formality supplies a proposed state pairing, not a functional assumption.
Check all matched successors and all outputs on arbitrary related states.
The extra three reference D bits must each match the same sign successor.
"""
import json
from pathlib import Path
import re
import sys

TOP = "groq_mxfp8_nvfp4_dot_engine"
TYPE = "DFFASRHQNx1_ASAP7_75t_R"
WIDTHS = dict(s1_valid_q=1, s1_accum_en_q=1, s1_accum_clear_q=1,
              s1_act_scale_q=8, s1_wt_scale_q=8, s1_tree_sum_q=32,
              s1_zero_skip_lanes_q=6, s1_block_zero_skip_q=1, s1_nan_inf_q=1,
              valid_o=1, unaccum_dot_o=32, dot_accum_o=32, dot_fp32_o=32,
              zero_skip_lanes_o=6, block_zero_skipped_o=1, nan_inf_flag_o=1)
BITS = [(n, i) for n, width in WIDTHS.items() for i in range(width)]
SIGN = ("s1_tree_sum_q", 28)  # Representative chosen in merged FM reference
COPIES = {("s1_tree_sum_q", i) for i in (29, 30, 31)}
STATES = [k for k in BITS if k not in COPIES]


def require(ok, why):
    if not ok:
        raise ValueError(why)


def pairs(text):
    regex = (rf"^  Ref +DFF +(?:Func|Name)\(Last\) +r:/WORK/{TOP}_P_LANES16/(\w+)_reg(?:\[(\d+)\])? *\n"
             rf"  Impl +DFF +(?:Func|Name)\(Last\) +i:/WORK/{TOP}/(_\d+_)/q_int_reg *$")
    matches = re.findall(regex, text, re.M)
    mapping = {(name, int(bit or "0")): cell for name, bit, cell in matches}
    require(len(matches) == len(set(mapping.values())) == len(mapping) == 161
            and set(mapping) == set(STATES), "not a complete one-to-one physical state map")
    return mapping


def flop_cuts(m, pair, gate):
    nets = m["netnames"]
    cells = m["cells"]
    clk = m["ports"]["clk"]["bits"]
    reset = m["ports"]["rst_n"]["bits"]
    require(len(clk) == len(reset) == 1 and clk != reset, "wrong clocks")
    origin = {}
    if gate:
        require({n for n, c in cells.items() if c["type"] == TYPE} == set(pair.values()),
                "gate register set drift")
        for bit, name in pair.items():
            pins = cells.pop(name)["connections"]
            require(set(pins) == {"CLK", "D", "QN", "SETN", "RESETN"}
                    and pins["CLK"] == clk and pins["RESETN"] == reset
                    and pins["SETN"] == ["1"] and len(pins["QN"]) == len(pins["D"]) == 1,
                    "unhandled polarity or reset")
            origin[bit] = (pins["QN"][0], pins["D"][0])
    else:
        qd = {}
        for name, c in list(cells.items()):
            if c["type"] != "$aldff":
                continue
            p = cells.pop(name)["connections"]
            params = c["parameters"]
            require(int(params["CLK_POLARITY"], 2) == 1 and int(params["ALOAD_POLARITY"], 2) == 0
                    and p["CLK"] == clk and p["ALOAD"] == reset
                    and p["AD"] == ["0"] * len(p["Q"]) and len(p["D"]) == len(p["Q"]),
                    "RTL event controls differ")
            for q, d in zip(p["Q"], p["D"]):
                require(q not in qd, "multiple Q drivers")
                qd[q] = d
        for n, width in WIDTHS.items():
            bits = nets[n]["bits"]
            require(len(bits) == width, "register width drift")
            for i, q in enumerate(bits):
                origin[n, i] = (q, qd.pop(q))
        require(not qd, "unobserved RTL register")
    require(len(set(q for q, _ in origin.values())) == len(origin), "aliased Q pins")
    require(not any("ff" in c["type"].lower() for c in cells.values()), "extra state")
    return origin


def expose_state(m, pair, gate):
    # Retain all original PI and PO. Connect the same 161 symbolic state
    # bits to Q or inverted QN, with no constraints on the next inputs.
    origin = flop_cuts(m, pair, gate)
    nets = m["netnames"]
    start = 1 + max(bit for net in nets.values() for bit in net["bits"] if isinstance(bit, int))
    state = {k: start + i for i, k in enumerate(STATES)}
    nxt = []
    for i, k in enumerate(BITS):
        key = SIGN if k in COPIES else k
        q, d = origin[key if gate else k]
        nxt.append(d)
        if gate and k in COPIES:
            continue
        name = f"state_driver_{i}"
        require(name not in m["cells"], "driver name already in use")
        m["cells"][name] = dict(type="$_NOT_" if gate else "$_BUF_", hide_name=0,
                                attributes={}, parameters={}, port_directions={"A": "input", "Y": "output"},
                                connections={"A": [state[key]], "Y": [q]})
    for n, direction, bits in (("present", "input", list(state.values())), ("successor", "output", nxt)):
        require(n not in nets and n not in m["ports"], "state port collision")
        m["ports"][n] = dict(direction=direction, bits=bits)
        nets[n] = dict(hide_name=0, bits=bits, attributes={})


def build(report):
    mapping = pairs(report.read_text())
    common = None
    for side in ("ref", "gate"):
        data = json.loads(Path(side + ".json").read_text())
        require(list(data["modules"]) == [TOP], "extra modules")
        m = data["modules"][TOP]
        interface = {k: (v["direction"], len(v["bits"])) for k, v in m["ports"].items()}
        if common is None:
            common = interface
        require(interface == common, "different ports")
        expose_state(m, mapping, side == "gate")
        Path(side + "_step.json").write_text(json.dumps(data))
    Path("states.json").write_text(json.dumps(
        [[n, i, mapping[SIGN if (n, i) in COPIES else (n, i)]] for n, i in BITS], indent=2))
    print("DOT_RELATION states=161 copies=3 next=164 primary_inputs=281 primary_outputs=105")


if __name__ == "__main__":
    build(Path(sys.argv[1]))
