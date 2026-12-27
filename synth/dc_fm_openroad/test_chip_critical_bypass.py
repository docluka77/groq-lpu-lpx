import unittest

from chip_critical_bypass import edits_for_paths


def fixture(pins):
    data = """  BUFx5_ASAP7_75t_R lpx_eco_b0 (
    .A(source),
    .Y(lpx_eco_n0)
  );
  BUFx10_ASAP7_75t_R lpx_eco_b1 (
    .A(lpx_eco_n0),
    .Y(lpx_eco_n1)
  );
"""
    for i in range(pins):
        data += f"""  INVx1_ASAP7_75t_R _{i}_ (
    .A(lpx_eco_n1),
    .Y(y{i})
  );
"""
    return data.encode()


def path(i):
    return f"""            lpx_eco_n1 (net)
   21.3000    0.0000  140.3000 ^ _{i}_/A (INVx1_ASAP7_75t_R)
""".encode()


class DataBypass(unittest.TestCase):
    def test_both_corners_first(self):
        data = fixture(3)
        edits, pins = edits_for_paths(data, {"tt": path(0), "ss": path(0) + path(1)}, set(), 1)
        (lo, hi, root), = edits
        self.assertEqual((data[lo:hi], root), (b"lpx_eco_n1", b"source"))
        self.assertEqual(pins[0]["depth"], 2)
        self.assertEqual(pins[0]["sink"], "_0_/A")
        self.assertEqual(pins[0]["corners"], ["ss", "tt"])

    def test_live_leaf(self):
        edits, _ = edits_for_paths(fixture(2), {"ss": path(0) + path(1)}, set(), 2)
        self.assertEqual(len(edits), 1)

    def test_protected_driver(self):
        with self.assertRaisesRegex(ValueError, "No eligible"):
            edits_for_paths(fixture(2), {"tt": path(0)}, {b"source"}, 1)

    def test_stale_report(self):
        with self.assertRaisesRegex(ValueError, "STA pin"):
            edits_for_paths(fixture(2), {"ss": path(8)}, set(), 1)


if __name__ == "__main__":
    unittest.main()
