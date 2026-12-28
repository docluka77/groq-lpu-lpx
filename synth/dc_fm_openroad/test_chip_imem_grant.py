from hashlib import sha256
import unittest

from chip_imem_grant import common


def sample():
    rows, reports = {}, {}
    launch = "INV:u_imem.gen_predecode.gen_fetch[1].row_hit [2]"
    for corner in ("tt", "ss"):
        for side in ("w", "e", "unnamed"):
            bank = "e" if side == "unnamed" else side
            key = corner + "_" + side
            labels = ["u_imem.gen_predecode.gen_fetch[1].row_hit[2]", "lpx_eco_n1",
                      "core.imem_vliw_bundle_i[280]", "lpx_eco_n2", "core.slice_vliw_valid_o[1]",
                      "kv_w_hit", "lpx_eco_n3", "dma_mem_" + bank + "_wr_en",
                      "core.u_mem_" + bank + ".gen_banks[0].bank_addr[1]"]
            lines = ["Startpoint: _1_ (flop)", "Endpoint: _2_ (flop)"]
            for i, net in enumerate(labels):
                lines += [f"    {net} (net)", f"  1.0 0.0 10.0 ^ _{i}_/A (AND2x1_ASAP7_75t_R)"]
            data = "\n".join(lines).encode()
            reports[key] = data
            rows[key] = dict(launch=launch, start="_1_/QN", end="_2_/D", detail_slack_ps=-1,
                             detail_sha256=sha256(data).hexdigest(), corner=corner, nets=labels)
    return rows, reports, {"_1_": launch}


class GrantTest(unittest.TestCase):
    def test_before_kv_after_fetch(self):
        selected = common(*sample())
        self.assertIn(b"lpx_eco_n2", selected)
        self.assertNotIn(b"lpx_eco_n1", selected)
        self.assertNotIn(b"lpx_eco_n3", selected)

    def test_missing_intersection(self):
        rows, reports, names = sample()
        data = reports["ss_e"].replace(b"_3_/A", b"_3_/B")
        reports["ss_e"] = data
        rows["ss_e"]["detail_sha256"] = sha256(data).hexdigest()
        with self.assertRaisesRegex(ValueError, "No common"):
            common(rows, reports, names)

    def test_wrong_bank(self):
        rows, reports, names = sample()
        rows["tt_w"], reports["tt_w"] = rows["tt_e"], reports["tt_e"]
        with self.assertRaisesRegex(ValueError, "side"):
            common(rows, reports, names)

    def test_wrong_start(self):
        rows, reports, names = sample()
        names["_1_"] = "INV:other"
        with self.assertRaisesRegex(ValueError, "IMEM"):
            common(rows, reports, names)

    def test_integrity(self):
        rows, reports, names = sample()
        reports["ss_unnamed"] += b" "
        with self.assertRaisesRegex(ValueError, "Stale"):
            common(rows, reports, names)

    def test_clean_path(self):
        rows, reports, names = sample()
        rows["tt_w"]["detail_slack_ps"] = 1
        with self.assertRaisesRegex(ValueError, "failing"):
            common(rows, reports, names)


if __name__ == "__main__":
    unittest.main()
