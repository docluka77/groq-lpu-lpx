from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from chip_routed_launches import CONTROL, NAMES, audit, classify, launches, segments


def fixture():
    for i, name in enumerate(sorted(NAMES)):
        yield f" DFFASRHQNx1_ASAP7_75t_R _{i}_ (.CLK(c),".encode()
        yield b"    .D(d),"
        yield f"    .QN(q{i}),".encode()
        yield f" INVx1_ASAP7_75t_R inv{i} (.A(q{i}),".encode()
        yield f"    .Y({name}));".encode()


class RoutedLaunchTest(unittest.TestCase):
    def test_complete(self):
        found = launches(fixture())
        self.assertEqual(set(found.values()), {n.lstrip("\\") for n in NAMES})

    def test_faults(self):
        for pattern, new in [(b"INVx1", b"BUFx1"), (b".A(q5)", b".A(q6)"),
                             (b".QN(q2)", b".QN(q3)"), (CONTROL.encode(), b"unknown")]:
            with self.assertRaises(ValueError):
                launches(row.replace(pattern, new) for row in fixture())

    def test_disjoint(self):
        names = {"a": CONTROL, "b": "u_imem.row"}
        pts = {"q1": ("a", -10), "q2": ("b", -2), "q3": ("port", -1), "q4": ("a", -20)}
        result = classify(pts, names)
        self.assertEqual(result["dma_overlap"]["sum_ps"], -30)
        self.assertEqual(result["dma_overlap"]["end"], "q4")
        self.assertEqual(result["imem_row_hit"]["endpoints"], 1)
        self.assertEqual(result["other"]["endpoints"], 1)
        with self.assertRaises(ValueError):
            classify({"q": ("a", 0.25)}, names)

    def test_split(self):
        header = ("Startpoint: X\nEndpoint: Q\nPath Group: core\nPath Type: max\nCorner: tt\n")
        end = ("1 1 30.0 ^ Q/D (DFF)\n30.0 data arrival time\n-5.0000 slack (VIOLATED)\n")
        launch = ("1 1 1 5 ^ X (in)\n1 1 7 ^ lpx_hold_7_src/A (BUF)\n"
                  "1 1 1 11 ^ lpx_hold_7_src/Y (BUF)\n")
        row = segments(header + launch + end, "tt", "stream")
        self.assertEqual((row["to_split_ps"], row["after_split_ps"]), (6, 19))
        fifo = ("1 1 4 ^ X/CLK (DFF)\n1 1 1 6 ^ X/QN (DFF)\n"
                "1 1 1 21 ^ gate/Y (AND)\ndma_mem_e_wr_en (net)\n")
        row = segments(header + fifo + end, "tt", "fifo_e")
        self.assertEqual((row["to_split_ps"], row["after_split_ps"]), (15, 9))
        with self.assertRaisesRegex(ValueError, "write enable"):
            segments(header + fifo + end, "tt", "fifo_w")
        with self.assertRaisesRegex(ValueError, "chain"):
            segments(header + launch.replace("src/Y", "src/A") + end, "tt", "scale")
        with self.assertRaisesRegex(ValueError, "buffer pin"):
            segments(header + launch.replace("7_src/A", "9_src/A") + end, "tt", "stream")
        with self.assertRaisesRegex(ValueError, "capture"):
            segments(header + fifo + end.replace("Q/D", "Z/D"), "tt", "fifo_e")

    def test_export(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            start = next(pin for pin, net in launches(fixture()).items() if net == CONTROL)
            netlist = root / "routed_netlist.v"
            netlist.write_bytes(b"\n".join(fixture()) + b"\n")
            core = dict(start=start.split("/")[0], end="ff", slack_ps=-1.25)
            metrics = dict(per_group_search_limit=4,
                           nonpositive_path_counts={"tt_max": 1, "ss_max": 1},
                           paths={c: {"max": {"core": core}} for c in ("tt", "ss")})
            for c in ("tt", "ss"):
                (root / f"{c}_max_nonpositive.rpt").write_text(
                    f"Startpoint Endpoint Slack\n------\n{start} ff/D -1.2500\n")

            def seal():
                (root / "metrics.json").write_text(json.dumps(metrics))
                (root / "products.sha256").write_text("".join(
                    f"{sha256(p.read_bytes()).hexdigest()}  {p.name}\n"
                    for p in sorted(root.iterdir()) if p.name != "products.sha256"))

            seal()
            self.assertEqual(audit(root)["ss"]["groups"]["dma_overlap"]["endpoints"], 1)
            metrics["per_group_search_limit"] = 1
            seal()
            with self.assertRaisesRegex(ValueError, "truncated"):
                audit(root)
            metrics["per_group_search_limit"] = 4
            core["start"] = "other"
            seal()
            with self.assertRaisesRegex(ValueError, "core path"):
                audit(root)
            netlist.write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "modified"):
                audit(root)


if __name__ == "__main__":
    unittest.main()
