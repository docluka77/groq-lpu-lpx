# Programmed matrix tile

Run `python3 -B uvm_tb/vcs/run.py --out "$RUN" --jobs 1 linear_vliw` with a fresh
output path and VCS / UVM 1.2. [Assembler](../../../compiler/groq_linear_vliw.py)
and [testbench](tb.sv) feed the optional `P_PROGRAM=1` path in
[linear32](../../../rtl/groq_linear32.sv). Existing callers keep the autonomous schedule.

One program image has 256 cycles × 8 slots × 144 bits. The 368 active slots load
16 weight rows, then execute 16 rows × 3 accumulator byte planes at II=4.
The first activation waits for a simultaneous grant at PC 32. The remaining
schedule runs without stalls. NIM destination +1 is relocated modulo eight.
DMA, ticket generation, return timing checks and signed reduction stay in RTL.
All eight LPUs receive the programmed slice bundles. Each application produces
a 16 × 32 output tile from 64 signed input lanes.

## Recorded regression

On rgsver (node02), VCS X-2025.06-SP1, UVM 1.2, one pinned CPU, one job,
base `8f81f84` plus this change. Seed 9700 compared two back-to-back tiles
against unpartitioned signed dot products, including −128 × −128 and −128 × 127.
All 1,024 outputs matched. There were 768 issues and 768 commits, zero UVM
errors and zero fatals. Seed 9701 replaced PC 43's NIM send with a NOP.
The required TRANSPORT fatal occurred. This test covers the matrix path only.
