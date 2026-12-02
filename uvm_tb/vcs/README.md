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

## External operator library regression

The oracle uses ONNX 1.16.2 (`onnx.reference.ReferenceEvaluator`). It loads the upstream TensorProto inputs and outputs for `test_add_uint8`, `test_sub_uint8`, `test_mul_uint8` and `test_quantizelinear` from the wheel. The three unsigned arithmetic fixtures have operands and outputs in the signed VXM range. Zero-padding fills the last 16-lane transfer. The quantizer fixture subtracts the unsigned zero point of 128 when comparing with the signed hardware encoding.

Each software seed also generates 256 sets of 16-lane inputs for ten instructions. ONNX performs wide integer arithmetic and reductions. A Clip node models signed byte saturation, Mul followed by Add models FMA, and scalar symmetric QuantizeLinear checks nearest-even scaling. The checker compares both the packed stream and 32-bit lane accumulators. All fifteen active VXM opcodes are exercised. Four nonlinear tables are replayed from the repository compiler with ONNX Gather at every byte input. The fused SwiGLU path sweeps all 65,536 ordered byte pairs. This checks the hardware/compiler table contract. The seed receipt separately characterizes SiLU and GELU against the mathematical ONNX operators on Q1.6 inputs; these errors are reported independently of the exact LUT verdict.

The tested Python dependencies are listed in `uvm_tb/vcs/onnx_vxm/requirements.txt`. The following example runs three reproducible batches from the repository root. Each batch uses two different CPU seeds. Use an unused output directory for each run. The build directory retains the generated vectors and software seed/version receipt alongside the VCS logs.

```sh
set -e
for seed in 40517 40519 40521; do
  OPLIB_SEED="$seed" python3 -B uvm_tb/vcs/run.py onnx_vxm --out "build/onnx_vxm-$seed" --jobs 1
done
```
