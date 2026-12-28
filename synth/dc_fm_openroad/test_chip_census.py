"""Small structural controls for the mapped endpoint census."""
import unittest

from check_chip_census import (DOT_ALIAS, FIFO, HOST_CONTROL, crossings, dot_registers,
                               fifo_drivers, fifo_storage, partition)


def example_fifo(width):
    """Small flat ASAP7 write-path fixture; same cones, no chip dependencies."""
    host = {f"control{i}/D": {b"D": name, b"QN": b"ctrl%d" % i}
            for i, name in enumerate(sorted(HOST_CONTROL))}
    controls = {p[b"D"]: p[b"QN"] for p in host.values()}
    cells = []

    def gate(op, y, **pins):
        args = b",\n".join(b"    .%s(%s)" % (k.encode(), v) for k, v in pins.items())
        cells.append(b"  %sx1_ASAP7_75t_R g%d (\n%s,\n    .Y(%s)\n  );\n" %
                     (op, len(cells), args, y))
        return y

    reset = gate(b"BUF", b"rst", A=FIFO+b"wr_rst_n")
    ptr = [controls[FIFO + b"wr_bin_next [%d]" % i] for i in range(3)]
    positive = [gate(b"INV", b"ptr%d" % i, A=ptr[i]) for i in range(3)]
    fields = [b"s_axis_tdata[%d]" % i for i in range(128)]
    fields.extend([b"s_axis_tlast", b"s_axis_tuser[0]", b"s_axis_tuser[1]"])
    if width == 147:
        for byte in range(16):
            parity = fields[8*byte]
            for i in range(1, 8):
                parity = gate(b"XOR2", b"xor%d_%d" % (byte, i), A=parity, B=fields[8*byte+i])
            fields.append(parity)
    for row in range(8):
        match = [(positive if row & (1 << i) else ptr)[i] for i in range(3)]
        enable = gate(b"AND5", b"en%d" % row, A=FIFO+b"wr_valid_i",
                      B=controls[FIFO+b"wr_full_next"], C=match[0], D=match[1], E=match[2])
        for bit, field in enumerate(fields):
            name = b"r%db%d" % (row, bit)
            hold = gate(b"NOR2", b"h"+name, A=b"q"+name, B=enable)
            d = gate(b"AO21", b"d"+name, A1=field, A2=enable, B=hold)
            host[name.decode()+"/D"] = {b"D": d, b"QN": b"q"+name, b"CLK": b"s_axis_aclk",
                                        b"RESETN": reset, b"SETN": b"1'h1"}
    return host, b"".join(cells)


class FifoCensus(unittest.TestCase):
    def test_both_widths(self):
        for width in (131, 147):
            host, blob = example_fifo(width)
            actual, storage = fifo_storage(host, fifo_drivers(blob))
            self.assertEqual(actual, width)
            self.assertEqual(len(storage), 8*width)
            self.assertIn(f"r7b{width-1}/D", storage)

    def test_wrong_pin(self):
        host, blob = example_fifo(147)
        driver = fifo_drivers(blob)
        bit = host["r0b131/D"]
        for pin, wrong in ((b"CLK", b"clk"), (b"RESETN", b"other_rst"),
                           (b"QN", b"qr0b132"), (b"D", b"dr1b131")):
            original = bit[pin]
            bit[pin] = wrong
            with self.assertRaises(ValueError):
                fifo_storage(host, driver)
            bit[pin] = original

    def test_wrong_cone_same_count(self):
        host, blob = example_fifo(147)
        for old, new in ((b"XOR2x1", b"XNOR2x1"),
                         (b".B(s_axis_tdata[1])", b".B(s_axis_tdata[8])"),
                         (b".A1(xor0_7)", b".A1(xor1_7)"),
                         (b".A1(s_axis_tdata[0])", b".A1(s_axis_tdata[1])"),
                         (b".B(en0)", b".B(en1)")):
            self.assertIn(old, blob)
            with self.assertRaises(ValueError):
                fifo_storage(host, fifo_drivers(blob.replace(old, new, 1)))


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
