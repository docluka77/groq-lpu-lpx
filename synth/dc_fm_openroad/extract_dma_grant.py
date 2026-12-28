"""Cut only the DMA clocked block. Retain both source snapshots for review."""
from hashlib import sha256
from pathlib import Path

GOLD_SHA256 = "1fbea31856c438ca83d21b8b913ff5db5a214aa1c65f0342d7d72ba7713a581c"
HEADER = "module groq_pcie_c2c_dma #("
CLOCKED = "  always_ff @(posedge clk or negedge rst_n) begin"
PORTS = """  input logic active_i,
  input logic [1:0] target_i,
  input logic [594:0] other_i,
  output logic [2:0] decisions_o,
"""
CUT = """  // Common unconstrained pre-edge state. Array element 0 is the MSB.
  assign dma_active_q = active_i;
  assign dma_target_q = target_i;
  assign {desc_ring_q[0], desc_ring_q[1], desc_ring_q[2], desc_ring_q[3],
          head_ptr_q, tail_ptr_q, desc_count_q, dma_sel_q, addr_q, stride_q,
          rem_beats_q, imem_upper_q, dma_done_irq_q, completed_desc_cnt_q,
          beats_transferred_q} = other_i;
  assign decisions_o = {do_push, do_pop, beat_fire};
endmodule
"""


def cut(source, name):
    # The package is compiled once as a separate source in the same unit.
    if source.count(HEADER) != 1 or source.count(CLOCKED) != 1:
        raise ValueError("expected exactly one module header and one DMA state block")
    body = source.split(HEADER)[1].split(CLOCKED)[0]
    if body.count("\n) (\n") != 1:
        raise ValueError("unexpected port list")
    return f"module dma_grant_{name} #(" + body.replace("\n) (\n", "\n) (\n" + PORTS) + CUT


def extract(gold, dut):
    if sha256(gold).hexdigest() != GOLD_SHA256:
        raise ValueError("unexpected reference DMA source")
    # Only original lines 193-194 and 199-200 may be replaced. This also
    # checks the entire sequential logic and embedded properties byte for byte.
    lines = gold.splitlines(keepends=True)
    before, middle, after = (b"".join(part) for part in
                             (lines[:192], lines[194:198], lines[200:]))
    # The parity variant also rewrites the error predicate. Pin the reviewed
    # result and check unchanged prefix, middle, state and assertions.
    if sha256(dut).hexdigest() in {
        "6faf7f9f50026073174926144f60985c369680f7b67c37de02b09a868f70a947",
    }:
        before = b"".join(lines[:177])
        common = b"".join(lines[180:192])
        if dut.count(common) != 1:
            raise ValueError("unexpected DMA handshake or retirement change")
    if not (dut.startswith(before) and dut.endswith(after) and
            dut[len(before):-len(after)].count(middle) == 1):
        raise ValueError("DMA changes outside the two grant sites")
    ref = cut(gold.decode(), "gold")
    candidate = cut(dut.decode(), "dut")
    # Inject a specific one-sided broadcast error in the actual grant logic.
    guard = "(req_both && !vliw_sram_e_busy_i)"
    if candidate.count(guard) != 1:
        raise ValueError("expected west broadcast guard exactly once")
    return ref, candidate, candidate.replace(guard, "req_both")


if __name__ == "__main__":
    views = extract(Path("old.sv").read_bytes(), Path("new.sv").read_bytes())
    for path, view in zip(("gold.sv", "dut.sv", "mutant.sv"), views):
        with open(path, "x", encoding="utf-8") as stream:
            stream.write(view)
