"""Small in-memory netlists and directed STA reports for chip_mem_cone."""
import hashlib
from types import SimpleNamespace
import unittest

if __package__:
    from . import chip_mem_cone as audit
else:
    import chip_mem_cone as audit


def bank(side, index):
    return f"\\gen_superlane[0].u_lpu_core.u_mem_{side}.gen_banks[{index}].bank_addr"


def cell(kind, inst, **pins):
    body = ",\n".join(f"    .{key}({value})" for key, value in pins.items())
    return f"  {kind}_ASAP7_75t_R {inst} (\n{body}\n  );\n"


def design(hit=True, alias=False):
    text = ("module test;\n  input clk;\n  input in_data;\n  wire effective_icu_en;\n"
            "  wire [2:0] routed;\n")
    text += cell("DFF", "start", CLK="clk", D="in_data", QN="launch")
    text += cell("INV", "icu", A="launch", Y="effective_icu_en")
    text += cell("DFF", "barrier", CLK="clk", D="effective_icu_en", QN="registered")
    for side in "we":
        for index in range(4):
            name = bank(side, index)
            text += f"  wire [2:0] {name} ;\n"
            routed = alias and side == "w" and index == 2
            if routed:
                text += f"  assign {name} = {{ routed[2:1], routed[0] }};\n"
            for bit in range(3):
                inst = f"b{side}{index}_{bit}"
                src = "effective_icu_en" if hit and inst == "bw2_0" else "registered"
                out = f"routed[{bit}]" if routed else f"{name} [{bit}]"
                text += cell("BUF", inst, A=src, Y=out)
    end_net = bank("w", 2) + " [0]" if hit else "effective_icu_en"
    return text + cell("DFF", "endff", CLK="clk", D=end_net, QN="q") + "endmodule\n"


def report(corner, hit):
    hop = "  1.0  3.0 ^ bw2_0/Y (BUF_ASAP7_75t_R)\n" if hit else ""
    arrival = "3.0" if hit else "2.0"
    slack = "-1.0   slack (VIOLATED)" if hit else "0.0   slack (MET)"
    return f"""Startpoint: start (flip-flop)
Endpoint: endff (flip-flop)
Path Group: core
Path Type: max
Corner: {corner}
  0.0  0.0 ^ start/CLK (DFF_ASAP7_75t_R)
  1.0  1.0 ^ start/QN (DFF_ASAP7_75t_R)
  1.0  2.0 v icu/Y (INV_ASAP7_75t_R)
{hop}  0.0  {arrival} ^ endff/D (DFF_ASAP7_75t_R)
       {arrival} data arrival time
       2.0 data required time
       2.0 data required time
      -{arrival} data arrival time
       {slack}
"""


class Reports(dict):
    def __init__(self, text, hit=True):
        digest = hashlib.sha256(text.encode()).hexdigest()
        super().__init__({"inputs.log": f"host\ndate\ncpu\nsta\n{digest}  mapped.v\n",
                          "tt_icu.rpt": report("tt", hit), "ss_icu.rpt": report("ss", hit)})

    def __truediv__(self, key):
        return SimpleNamespace(read_text=lambda: self[key])


def analyze(text, sta=None):
    return audit.trace(SimpleNamespace(read_bytes=text.encode), sta)


class MemConeTests(unittest.TestCase):
    def test_host_boundary(self):
        gates = {}
        for side in (b"w", b"e"):
            prefix = audit.PREFIX + b"sram_" + side + b"_wr_"
            gates[prefix + b"en"] = (audit.ROOT,)
            for field, width in ((b"bank", 2), (b"addr", 3)):
                for bit in range(width):
                    gates[prefix + field + b" [%d]" % bit] = (audit.ROOT,)
        gates[audit.ROOT] = (b"in_data",)
        gates[b"h"] = (audit.PREFIX + b"sram_w_wr_en",)
        gates[b"s"] = (audit.PREFIX + b"sram_e_wr_addr [2]", audit.ROOT)
        check = lambda: audit.outside_host({"only_host": b"h", "both": b"s"},
                                           audit.ROOT, gates, {}, {b"in_data"})
        self.assertEqual(check(), ["both"])
        del gates[audit.PREFIX + b"sram_e_wr_bank [0]"]
        with self.assertRaises(ValueError):
            check()

    def test_one_hit_and_registered_boundary(self):
        for alias in (False, True):
            with self.subTest(alias=alias):
                text = design(alias=alias)
                result = analyze(text, Reports(text))
                self.assertEqual(result["bits_checked"], 24)
                self.assertEqual(result["bits_from_icu"], 1)
                self.assertEqual(result["bits_from_icu_by_side"], {"w": 1, "e": 0})
                self.assertTrue(result["bank_addr"]["w2[0]"]["via_icu"])
                for corner in ("tt", "ss"):
                    path = result["directed_icu"][corner]
                    self.assertEqual(path["arrival_ps"], 3.0)
                    self.assertEqual(path["slack_ps"], -1.0)
                    self.assertEqual(path["bank_addr"], [
                        {"cell": "bw2_0", "arrival_ps": 3.0, "bits": ["w2[0]"]}])

    def test_no_bank_on_icu_path(self):
        text = design(hit=False)
        result = analyze(text, Reports(text, hit=False))
        self.assertEqual(result["bits_from_icu"], 0)
        self.assertEqual(result["directed_icu"]["tt"]["bank_addr"], [])
        self.assertNotIn("directed_icu", analyze(text))

    def test_missing_or_invalid_driver(self):
        text = design()
        replacements = (
            ("wire effective_icu_en;", "wire missing;"),
            (".Y(effective_icu_en)", ".Y(other)"),
            (f"wire [2:0] {bank('e', 2)}", "wire [2:0] missing"),
            (f".Y({bank('e', 0)} [2])", ".Y(other)"),
            (".A(registered)", ".A(undriven)"),
            (".A(registered)", ".A(undriven),\n    .B(effective_icu_en)"),
            (".A(registered)", f".A({bank('w', 0)} [0])"),
            (".QN(launch)", ".QN(registered)"),
            ("  INV_ASAP7", " INV_ASAP7"),
        )
        for old, new in replacements:
            with self.subTest(old=old, new=new), self.assertRaises(ValueError):
                analyze(text.replace(old, new, 1))

    def test_bad_alias(self):
        text = design(alias=True)
        for rhs in (bank("w", 2), "routed[1:0]", "routed & mask", "unknown_bus"):
            with self.subTest(rhs=rhs), self.assertRaises(ValueError):
                analyze(text.replace("{ routed[2:1], routed[0] }", rhs))

    def test_bound_digest(self):
        with self.assertRaisesRegex(ValueError, "netlist"):
            analyze(design(), Reports(design(hit=False)))
        reports = Reports(design())
        reports["inputs.log"] = "empty"
        with self.assertRaisesRegex(ValueError, "digest"):
            analyze(design(), reports)

    def test_reject_wrong_path(self):
        text = design()
        for old, new in (("Corner: ss", "Corner: tt"), ("Type: max", "Type: min"),
                         ("-1.0   slack", "-0.5   slack"), ("3.0 ^ endff", "4.0 ^ endff"),
                         ("bw2_0/Y", "absent/Y"), ("bw2_0/Y", "be0_0/Y"),
                         ("icu/Y", "icu/A"), ("endff/D", "barrier/D"),
                         ("INV_ASAP7", "BUF_ASAP7"), ("start/QN", "start/Q")):
            with self.subTest(old=old, new=new), self.assertRaises(ValueError):
                reports = Reports(text)
                reports["ss_icu.rpt"] = reports["ss_icu.rpt"].replace(old, new)
                analyze(text, reports)

    def test_valid_path_but_unrelated_to_icu(self):
        # Bypass the ICU in both the report and its gate-level connectivity.
        text = design().replace(".A(effective_icu_en)", ".A(launch)")
        reports = Reports(text)
        for corner in ("ss", "tt"):
            key = corner + "_icu.rpt"
            reports[key] = reports[key].replace("  1.0  2.0 v icu/Y (INV_ASAP7_75t_R)\n", "")
        with self.assertRaisesRegex(ValueError, "ICU driver"):
            analyze(text, reports)


if __name__ == "__main__":
    unittest.main()
