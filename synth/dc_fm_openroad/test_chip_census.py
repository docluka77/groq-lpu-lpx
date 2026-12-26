"""Small structural controls for the mapped endpoint census."""
import unittest

from check_chip_census import DOT_ALIAS, FIFO, crossings, dot_registers, partition


class Census(unittest.TestCase):
    def setUp(self):
        self.domains, self.qn, self.pins, self.inv, self.timed = {}, {}, {}, {}, set()
        for ptr, src, dst in ((b"rd", "core", "host_clk"), (b"wr", "host_clk", "core")):
            for bit in range(4):
                part = ptr.decode() + str(bit)
                launch, first, second = (part + suffix for suffix in "abc")
                x, y = (part + "x").encode(), (part + "y").encode()
                bus = FIFO + ptr
                tag = b" [%d]" % bit
                name = bus + (b"_gray_q" if bit < 3 else b"_bin_q") + tag
                sync = bus + b"_gray_sync1_q" + tag
                self.domains.update({launch: src, first: dst, second: dst})
                self.timed.update((launch, second))
                self.inv.update({name: x, sync: y})
                self.pins.update({name: [first], sync: [second]})
                self.qn.update({x: launch, y: first})

    def check(self):
        return crossings(self.domains, self.qn, self.pins, self.inv, self.timed)

    def test_two_directions_and_msb(self):
        result = self.check()
        self.assertEqual(len(result), 8)
        self.assertTrue(result["rd3b"]["pointer"].endswith("rd_bin_q [3]"))
        self.assertEqual(result["wr0b"]["stage2"], "wr0c")

    def test_clock_error(self):
        self.domains["rd0a"] = "host_clk"
        with self.assertRaises(ValueError):
            self.check()

    def test_bit_swap(self):
        self.qn[b"wr1y"], self.qn[b"wr2y"] = self.qn[b"wr2y"], self.qn[b"wr1y"]
        with self.assertRaises(ValueError):
            self.check()

    def test_untimed_second_stage(self):
        self.timed.remove("wr3c")
        with self.assertRaises(ValueError):
            self.check()

    def test_dot_sign_alias(self):
        full, narrow = list(range(32)), [*range(28), 31]
        self.assertEqual(dot_registers(b"", full), 32)
        self.assertEqual(dot_registers(DOT_ALIAS, narrow), 29)
        for blob, bits in ((b"", narrow), (DOT_ALIAS, full), (DOT_ALIAS, narrow[:-1]),
                           (DOT_ALIAS.replace(b"[31]", b"[30]", 1), narrow),
                           (DOT_ALIAS, narrow + [31]), (DOT_ALIAS * 2, narrow)):
            with self.assertRaises(ValueError):
                dot_registers(blob, bits)

    def test_partition(self):
        domains = dict(a="core", b="host_clk", c="core", d="core")
        partition(domains, {"core": {"a"}, "host_clk": {"b"}}, {"c"}, {"d"})
        for core in (set(), {"b"}, {"a", "d"}, {"unknown"}):
            with self.assertRaises(ValueError):
                partition(domains, {"core": core, "host_clk": {"b"}}, {"c"}, {"d"})


if __name__ == "__main__":
    unittest.main()
