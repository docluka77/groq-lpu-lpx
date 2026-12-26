"""Find SRAM flop correspondence from traces, then guide a full Formality proof.

The simulation supplies names only. No pin, input vector, register value
or constant is imposed on the equivalence run.
"""
import argparse
import json
from pathlib import Path
import re


def signals():
    names = []
    for row in range(8):
        for bit in range(72):
            names.append((f"mem[{row}][{bit}]", f"mem_reg[{row}][{bit}]"))
    for base, width in [("spare_word", 72), ("rdata", 72), ("mbist_addr", 3),
                        ("mbist_done", 1), ("mbist_fail", 1), ("mbist_sub", 1),
                        ("rvalid", 1), ("saved_valid_q", 1), ("saved_bad_q", 1)]:
        for b in range(width):
            suffix = f"[{b}]" if width > 1 else ""
            names.append((base + suffix, base + "_reg" + suffix))
    return names


def flops(gates):
    cells = re.findall(r"^  DFF(?:ASR)?HQNx1_ASAP7_75t_R (_\d+_) \(", gates.read_text(), re.M)
    if len(set(cells)) != 736 or len(cells) != 736:
        raise ValueError("Expected 736 distinct one-hot SRAM flops")
    return cells


def emit(cells):
    print(r"""
`timescale 1ns/1ps
module find_pairs;
  bit clk, rst_n, ce_n, we_n, slp_n, ds_n, sd_n, repair_en, mbist_en;
  bit [8:0] bwe_n;
  bit [2:0] addr, repair_addr;
  bit [71:0] wdata;
  wire [71:0] rdata, old_data;
  wire [1:0] pwr_mode, old_mode;
  wire rvalid, sram_ready, mbist_done, mbist_fail, ov, os, od, ofail;
  groq_sram_macro_sp gate (.*);
  reference_sram #(.DEPTH(8), .ADDR_W(3)) gold (
    .rdata(old_data), .pwr_mode(old_mode), .rvalid(ov), .sram_ready(os),
    .mbist_done(od), .mbist_fail(ofail), .*);
  bit [31:0] lfsr;
  task automatic tick;
    #2 clk = 1;
    #2;
    if ({rdata,pwr_mode,rvalid,sram_ready,mbist_done,mbist_fail} !==
        {old_data,old_mode,ov,os,od,ofail}) $fatal(1, "gate output differs");
""")
    print('    $display("TRACE %b %b %b", gold.mbist_state,')
    print('       {' + ',\n        '.join('gold.' + s for s, _ in signals()) + '},')
    print('       {' + ',\n        '.join('gate.' + s + '.q_int' for s in cells) + '});')
    print(r"""
    #1 clk = 0;
    #1;
  endtask
  initial begin
    lfsr = 32'h5cb12089;
    slp_n = 1; ds_n = 1; sd_n = 1;
    tick(); rst_n = 1;
    for (int i = 0; i < 32; i++) begin
      for (int r = 0; r < 9; r++) begin
        repair_en = r == 8;
        repair_addr = 0;
        addr = 3'(r);
        for (int b = 0; b < 72; b++) begin
          lfsr = lfsr * 32'd1664525 + 32'd1013904223;
          wdata[b] = lfsr[31];
        end
        we_n = 0; tick();
        we_n = 1; tick();
      end
    end
    for (int corrupt = 0; corrupt < 2; corrupt++) begin
      mbist_en = 0; we_n = 0; repair_en = 0;
      repair_addr = 3; addr = 3; wdata = '1; tick();
      mbist_en = 1;
      for (int k = 0; k < 90; k++) begin
        repair_en = corrupt && k < 8;
        tick();
        if (k == 14 || k == 40) begin
          slp_n = 0; tick(); slp_n = 1;
        end
      end
    end
    $display("SRAM_GATE_TRACE_PASS");
    $finish;
  end
endmodule
""")


def done_cell(mapped):
    # COMPLETE and done have identical signatures. Follow the output inverter.
    text = mapped.read_text()
    net, = re.findall(r"^\s+\.A\((_\d+_)\),\s+\.Y\(mbist_done\)", text, re.M)
    cell, = re.findall(r"^  DFFASRHQNx1_ASAP7_75t_R (_\d+_) \(\s+\.CLK\(clk\),"
                       r"\s+\.D\([^()]+\),\s+\.QN\(" + net + r"\)", text, re.M)
    return cell


def match(cells, log, done):
    lines = log.read_text()
    rows = re.findall(r"^TRACE ([01]{3}) ([01x]{729}) ([01x]{736})$", lines, re.M)
    if len(rows) != 763 or 'SRAM_GATE_TRACE_PASS' not in lines:
        raise ValueError(f"Incomplete traces: {len(rows)}")
    states, gold, impl = zip(*rows)
    if {int(s, 2) for s in states} != set(range(7)):
        raise ValueError("Incomplete March state coverage")
    by_trace = {t: c for t, c in zip(zip(*impl), cells) if c != done}
    if len(by_trace) != len(cells) - 1:
        raise ValueError("Ambiguous gate signatures")
    pairs = {}
    for (_, name), trace in zip(signals(), zip(*gold)):
        if name == "mbist_done_reg":
            if trace != tuple(bits[cells.index(done)] for bits in impl):
                raise ValueError("Mismatched done driver")
            pairs[name] = done
        else:
            pairs[name] = by_trace.pop(trace)
    fsm = [by_trace.pop(tuple(str(int(int(s, 2) == phase)) for s in states))
           for phase in range(7)]
    if by_trace or len(pairs) != 729:
        raise ValueError("Missing flops")
    Path("pairs.json").write_text(json.dumps(dict(pairs=pairs, one_hot=fsm), indent=2))
    print("set_fsm_state_vector {mbist_state_reg[2] mbist_state_reg[1] mbist_state_reg[0]} $ref_path")
    print("set_fsm_encoding {" + " ".join(f"S{n}=2#{n:03b}" for n in range(7)) + "} $ref_path")
    print("set_fsm_state_vector {" + " ".join(reversed(fsm)) + "} $impl_path")
    print("set_fsm_encoding {" + " ".join(f"S{n}=2#{1<<n:07b}" for n in range(7)) + "} $impl_path")
    for name, cell in pairs.items():
        print("set_user_match -type cell [format {%s/" + name + "} $ref_path] $impl_path/" + cell)


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("mapped", type=Path)
    ap.add_argument("--log", type=Path)
    args = ap.parse_args()
    names = flops(args.mapped)
    if args.log:
        match(names, args.log, done_cell(args.mapped))
    else:
        emit(names)
