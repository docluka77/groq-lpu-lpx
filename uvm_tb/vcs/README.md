# Dual-chip program and link VCS/UVM regression

The program test feeds instructions from each of the sixteen hardware program counters. On each boot it executes two cross-chip signed saturating INT8 adds, checks all 128 output bits on valid cycles, counts sends and deskew releases, and checks both barriers and the final HALT address. Link delays of zero and two cycles are covered. A one-bit perturbation of the expected second result qualifies the scoreboard. The pin and transport suites exercise CRC, holes, FIFO capacity, walking payload bits and bubbles.

Run from the repository root with Synopsys VCS and its bundled UVM 1.2 configured on PATH, a working simulator license, compatible C/C++ compilers, and Python 3.7 or later. The launcher accepts an unused output directory. Set VCS_CC and VCS_CXX when your simulator needs explicit compiler paths. Each suite keeps its compile log and a simulation log for each seed. The top-level results.tsv records the outcome of each case. An expected fault must trigger its named UVM checker. The native top suite also needs VCS_HOME and a C++17 compiler (CXX). The optional --coverage flag collects separate VCS databases for each case.

```bash
python3 -B uvm_tb/vcs/run.py groq_pc_program dual_pc_test --out build/vcs_directed --jobs 2
python3 -B uvm_tb/vcs/run.py groq_c2c_pins groq_lpu_transport --out build/vcs_extended --jobs 2 --coverage
```

## VXM arithmetic

`vxm_arithmetic` drives the registered slice and checks all 128 result bits, the sixteen 32-bit accumulator outputs and the two scalar reductions on every valid cycle. Six binary operations exercise every ordered pair of signed INT8 inputs. FMA alternates between its two addend sources. ReLU, reduction sum and reduction max use the same lane permutation. Quantization covers both rounding modes, shifts 0 through 7, 32-bit extrema and half-step cases. The negative case flips one expected lane bit.

```sh
python3 -B uvm_tb/vcs/run.py vxm_arithmetic --out build/vxm_arithmetic
```
