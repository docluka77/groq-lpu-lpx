"""In-memory smoke and mutation tests for the mapped endpoint reader."""
from hashlib import sha256
from pathlib import Path
import unittest
from unittest.mock import patch

if __package__:
    from . import chip_unconstrained as cu
else:
    import chip_unconstrained as cu


SDC = b"set_output_delay 120.0000 -clock [get_clocks {core}] -add_delay [get_ports {ready}]\n"
DATA = b"""module groq_lpu_chip_top(clk, s_axis_aclk, ready);
  input clk;
  input s_axis_aclk;
  output ready;
  wire [1:0] pair;
  wire a;
  wire b;
  wire c;
  wire d;
  wire e;
  wire f;
  assign pair = { 1'h1, 1'h0 };
  assign ready = pair[1];
  DFFHQNx1_ASAP7_75t_R src (
    .CLK(s_axis_aclk),
    .D(pair[0]),
    .QN(a)
  );
  INVx1_ASAP7_75t_R invert (
    .A(a),
    .Y(b)
  );
  DFFHQNx1_ASAP7_75t_R dst (
    .CLK(clk),
    .D(b),
    .QN(c)
  );
  NAND2x1_ASAP7_75t_R gate (
    .A(c),
    .B(pair[0]),
    .Y(d)
  );
  DFFHQNx1_ASAP7_75t_R last (
    .CLK(clk),
    .D(d),
    .QN(e)
  );
  TIELOx1_ASAP7_75t_R tie (
    .L(f)
  );
endmodule
"""
REPORT = b"Warning: There are 3 unconstrained endpoints.\n  ready\n  src/D\n  last/D\n"


class EndpointsTest(unittest.TestCase):
    def test_literal_alias_and_controlling_zero(self):
        result = cu.inspect(DATA, cu.endpoints(REPORT.decode()), SDC)
        self.assertEqual(result["counts"], {"constant": 2, "constant_gate": 1})
        self.assertEqual([e["value"] for e in result["endpoints"]], [1, 0, 1])
        self.assertFalse(result["unresolved"])
        tied = DATA.replace(b"ready = pair[1]", b"ready = f")
        self.assertEqual(cu.inspect(tied, ["ready"], SDC)["endpoints"][0]["value"], 0)

    def test_never_propagate_through_flop_or_waive_crossing(self):
        for clk, status in ((b"s_axis_aclk", "possible_cdc_first_stage"), (b"clk", "unresolved")):
            data = DATA.replace(b".CLK(s_axis_aclk)", b".CLK(" + clk + b")")
            result = cu.inspect(data, ["dst/D"], SDC)
            self.assertEqual(result["unresolved"], ["dst/D"])
            self.assertEqual(result["endpoints"][0]["classification"], status)

    def test_no_proof_by_default(self):
        for data, name, sdc in (
                (DATA, "ready", b""),
                (DATA, "absent/D", SDC),
                (DATA.replace(b"pair[0]", b"1'hx"), "src/D", SDC),
                (DATA.replace(b"NAND2x1", b"OTHERx1"), "last/D", SDC),
                (DATA.replace(b".A(c)", b".A(d)"), "last/D", SDC),
                (DATA.replace(b".CLK(clk)", b".CLK(missing)"), "last/D", SDC),
                (DATA.replace(b"ready", b"kv_pending_o"), "kv_pending_o",
                 SDC.replace(b"ready", b"kv_pending_o"))):
            self.assertEqual(cu.inspect(data, [name], sdc)["unresolved"], [name])
        with self.assertRaises(ValueError):
            cu.inspect(DATA.replace(b".Y(b)", b".Y(a)"), ["dst/D"], SDC)

    def test_reject_incomplete_or_extra_coverage(self):
        for text in (REPORT[:-10], REPORT.replace(b"src/D", b"ready"),
                     REPORT + b"Warning: No clock\n", b"Warning: There are 2 loops.\n"):
            with self.assertRaises(ValueError):
                cu.endpoints(text.decode())

    def test_provenance(self):
        def hashes(files):
            return b"".join(f"{sha256(data).hexdigest()}  {name}\n".encode()
                            for name, data in files.items())

        inputs = {"flat.v": DATA, "map.sdc": SDC}
        reports = {"coverage.rpt": REPORT, "sta.log": b"ASAP7_GROUP_STA_DONE\n",
                   "inputs.sha256": hashes(inputs)}
        files = dict(inputs, **reports)
        files["reports.sha256"] = hashes(reports)
        with patch.object(Path, "read_bytes", lambda path: files[path.name]), \
                patch.object(cu, "SDC", sha256(SDC).hexdigest()):
            self.assertEqual(cu.audit(Path("flat.v"), Path("groups"))["constant_endpoints"], 3)
            for name in files:
                with self.subTest(name=name), self.assertRaises(ValueError):
                    files[name] += b"\n"
                    try:
                        cu.audit(Path("flat.v"), Path("groups"))
                    finally:
                        files[name] = files[name][:-1]


if __name__ == "__main__":
    unittest.main()
