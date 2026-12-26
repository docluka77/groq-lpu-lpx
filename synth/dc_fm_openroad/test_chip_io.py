"""Exercise the mapped-chip KV guards without EDA tools or design files."""
import io
import unittest
from contextlib import redirect_stdout
from hashlib import sha256
from unittest.mock import Mock

from chip_io import check_map_io, check_output_sdc, emit_kv_targets, kv_paths, kv_ports


OLD = b"module groq_lpu_chip_top(clk, s_axis_tready);\n  output s_axis_tready;\nendmodule\n"
NEW = (b"module groq_lpu_chip_top(clk, s_axis_tready, kv_in_ready_o,\n    kv_pending_o);\n"
       b"  output s_axis_tready;\n  output kv_in_ready_o;\n  output kv_pending_o;\nendmodule\n")
LOG = "ASAP7_IO core_in=1607 core_out=753 host_in=148 host_out=1\n"
DIGEST = sha256(NEW).hexdigest()


def constraints(port):
    host = port == "s_axis_tready"
    return (f"set_output_delay {240 if host else 120}.0000 -clock "
            f"[get_clocks {{{'host_clk' if host else 'core'}}}] -add_delay [get_ports {{{port}}}]\n"
            f"set_load -pin_load 5.0000 [get_ports {{{port}}}]\n")


BASE = constraints("s_axis_tready") + "".join(constraints(f"data[{i}]") for i in range(751))
FRESH = BASE + constraints("kv_in_ready_o") + constraints("kv_pending_o")


def generate(mapped, sdc):
    output = io.StringIO()
    with redirect_stdout(output):
        emit_kv_targets(mapped, Mock(read_text=lambda: sdc))
    return output.getvalue()


class ChipIoTest(unittest.TestCase):
    def test_legacy_and_new(self):
        self.assertEqual(generate(OLD, BASE), "")
        self.assertFalse(check_map_io(LOG.replace("753", "751"), BASE, "", sha256(OLD).hexdigest()))
        targets = generate(NEW, FRESH)
        self.assertTrue(check_map_io(LOG, FRESH, targets, DIGEST))
        self.assertIn("foreach name {kv_in_ready_o kv_pending_o}", targets)
        self.assertIn("foreach corner {tt ss}", targets)
        self.assertIn("foreach delay {max min}", targets)
        self.assertIn("-to $endpoint", targets)

    def test_interface(self):
        for mapped in (NEW.replace(b", kv_in_ready_o", b""), NEW.replace(b"clk,", b"kv_pending_o,"),
                       NEW.replace(b"output kv_pending_o", b"input kv_pending_o"),
                       NEW.replace(b"output kv_in_ready_o", b"output [1:0] kv_in_ready_o")):
            with self.assertRaises(ValueError):
                generate(mapped, FRESH)
        with self.assertRaises(ValueError):
            kv_ports(b"module groq_lpu_chip_top(")

    def test_replay_preflight(self):
        for mapped, sdc in ((OLD, FRESH), (NEW, BASE)):
            with self.assertRaises(ValueError):
                generate(mapped, sdc)

    def test_bad_scope(self):
        targets = generate(NEW, FRESH)
        for log in (LOG * 2, LOG.replace("753", "752"), LOG.replace("753", "751"),
                    LOG.replace("host_out=1", "host_out=10"), LOG.replace("1607", "1608")):
            with self.assertRaises(ValueError):
                check_map_io(log, FRESH, targets, DIGEST)
        for bad in ("", targets * 2, targets.replace(DIGEST, "f" * 64)):
            with self.assertRaises(ValueError):
                check_map_io(LOG, FRESH, bad, DIGEST)

    def test_bad_constraints(self):
        delay, load = constraints("kv_in_ready_o").splitlines(keepends=True)
        for change in ("", delay, load, delay * 2 + load, delay + load * 2,
                       delay.replace("core", "host_clk") + load, delay.replace("120.", "121.") + load,
                       delay.replace("-add_delay", "-max") + load, delay + load.replace("5.", "6."),
                       constraints("other_o"), constraints("kv_pending_o"),
                       delay + load + "set_false_path -to [get_ports {kv_in_ready_o}]\n",
                       delay + load + "set_multicycle_path 2 -to [all_outputs]\n"):
            with self.subTest(change=change), self.assertRaises(ValueError):
                check_output_sdc(FRESH.replace(delay + load, change), True)

    def test_reports(self):
        class Reports(dict):
            def __truediv__(self, key):
                return Mock(is_file=lambda: key in self, read_text=lambda: self[key])
        reports = Reports()
        for port in ("kv_in_ready_o", "kv_pending_o"):
            for corner in ("tt", "ss"):
                for delay in ("max", "min"):
                    reports[f"{corner}_{delay}_{port}.rpt"] = (
                        f"Startpoint: _1_ (flop)\nEndpoint: {port} (output port clocked by core)\n"
                        f"Path Group: core\nPath Type: {delay}\nCorner: {corner}\n"
                        "clock network delay (ideal)\n-120.0000 1080.0000 output external delay\n"
                        "-10.0000 slack (VIOLATED)\n")
        for corner in ("tt", "ss"):
            self.assertEqual(len(kv_paths(reports, corner)), 4)
        key = "ss_min_kv_pending_o.rpt"
        original = reports.pop(key)
        with self.assertRaises(ValueError):
            kv_paths(reports, "ss")
        for old, new in (("kv_pending_o", "kv_in_ready_o"), ("min", "max"), ("ss", "tt"),
                         ("core", "host_clk"), ("-120.", "0."), ("ideal", "propagated"),
                         ("slack", "missing")):
            reports[key] = original.replace(old, new)
            with self.subTest(change=new), self.assertRaises(ValueError):
                kv_paths(reports, "ss")


if __name__ == "__main__":
    unittest.main()
