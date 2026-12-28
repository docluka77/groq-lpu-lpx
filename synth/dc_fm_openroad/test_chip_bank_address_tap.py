import unittest

from chip_bank_address_tap import plan


def fixture():
    lines = []
    for idx, (side, bank) in enumerate((("e", 1), ("e", 2), ("w", 1), ("w", 2))):
        p, q = 2*idx, 2*idx+1
        lines.append(f"""  BUFx5_ASAP7_75t_R lpx_eco_b{p} (
    .A(root{idx}),
    .Y(lpx_eco_n{p})
  );
  BUFx10_ASAP7_75t_R lpx_eco_b{q} (
    .A(lpx_eco_n{p}),
    .Y(lpx_eco_n{q})
  );
""")
        for j in range(3):
            i = idx*3+j
            lines.append(f"""  OR2x2_ASAP7_75t_R _{100+i}_ (
    .A(other),
    .B(lpx_eco_n{q}),
    .Y(mid{i})
  );
  OA31x2_ASAP7_75t_R _{200+i}_ (
    .A1(x),
    .A2(y),
    .A3(z),
    .B1(mid{i}),
    .Y(\\gen_superlane[0].u_lpu_core.u_mem_{side}.gen_banks[{bank}].bank_addr [{j}])
  );
""")
    return "".join(lines).encode()


class AddressTapTest(unittest.TestCase):
    def test_twelve_pins_only(self):
        data = fixture()
        edits, report = plan(data, set())
        self.assertEqual(len(edits), 12)
        self.assertEqual([x["sink"] for x in report], [f"_{i}_/B" for i in range(100, 112)])
        for i, (lo, hi, tap) in enumerate(edits):
            self.assertEqual(data[lo:hi], f"lpx_eco_n{2*(i//3)+1}".encode())
            self.assertEqual(tap, f"lpx_eco_n{2*(i//3)}".encode())

    def test_protected_root(self):
        with self.assertRaisesRegex(ValueError, "Invalid root"):
            plan(fixture(), {b"root1"})

    def test_missing_goal(self):
        with self.assertRaisesRegex(ValueError, "mapping"):
            plan(fixture().replace(b"bank_addr [2]", b"bank_data [2]", 1), set())

    def test_wrong_logic(self):
        with self.assertRaisesRegex(ValueError, "Missing buffered"):
            plan(fixture().replace(b"OR2x2", b"AND2x2", 1), set())

    def test_wrong_leaf(self):
        with self.assertRaisesRegex(ValueError, "Missing leaf"):
            plan(fixture().replace(b"BUFx10", b"BUFx5", 1), set())

    def test_shared_sink(self):
        with self.assertRaisesRegex(ValueError, "distinct inputs"):
            plan(fixture().replace(b".B1(mid2)", b".B1(mid1)", 1), set())

    def test_unbalanced_roots(self):
        with self.assertRaisesRegex(ValueError, "distinct inputs"):
            plan(fixture().replace(b".A(root0)", b".A(root1)"), set())


if __name__ == "__main__":
    unittest.main()
