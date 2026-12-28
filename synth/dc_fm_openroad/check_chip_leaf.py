"""Check one same-polarity clock resize and all data delay buffers."""
from hashlib import sha256
from pathlib import Path
import sys

from check_chip_delay import collapse, statements
from group_chip_slacks import require

OLD = (b"BUFx8_ASAP7_75t_R clkbuf_13_4119__f_clk (.A(clknet_11_1029_0_clk),\n"
       b"    .Y(clknet_13_4119__leaf_clk))")
NEW = OLD.replace(b"BUFx8_", b"BUFx16f_")


def compare(before, after, prior, count):
    require(0 < prior < count, "unexpected delay count")
    ref = collapse(statements(before), prior)
    dut = collapse(statements(after), count)
    require(ref.count(OLD) == dut.count(NEW) == 1, "unrecognized leaf or changed connectivity")
    dut[dut.index(NEW)] = OLD
    dut.sort()
    require(ref == dut, "netlist drift outside the one drive change and data delays")
    print("LEAF_STRUCTURAL_MATCH", count, len(ref), sha256(b";".join(ref)).hexdigest())


if __name__ == "__main__":
    compare(Path(sys.argv[1]), Path(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]))
