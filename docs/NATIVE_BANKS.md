# Native parameter SRAM and instruction banks

[Measured memory tests and parameter LEC](native_bank_measured.json) · [1RW wrapper](../rtl/groq_banked_sram.sv) · [Parameter banks](../rtl/groq_native_params.sv)

The original [port census](native_memory_ports.json) measured the RTL at
`5f0cd8c`. Its 105 asynchronous parameter reads include mutually exclusive
uses. The new parameter block takes one synchronous line request and up to
16 simultaneous table lookups. Loading and execution are separate phases.
A write consumes the port. No logic relies on the read value during a write
or when chip enable is low.

| Physical host index (128-bit words) | Contents | Access |
|---|---|---|
| 0–14,719 | 115 matrix tiles | 8 chips × 16 DMA beats per tile |
| 14,720–15,639 | 32 scales per tile | 1 line on launch, held through retirement |
| 15,640–15,799 | 2 RMS gains per layer | 512-bit half line |
| 15,800–15,959 | RoPE pairs | 256-bit quarter line |
| 15,960–24,151 | 512 embeddings | 512-bit half line |
| 24,152–24,575 | Reserved | Zero |
| 24,576–25,087 | 512 exponential entries | Low 32 bits, broadcast write |
| 25,088–25,600 | 513 sigmoid entries | Low 32 bits, broadcast write |

Eight 4,096 × 128 stripes receive consecutive words. At DMA beat seven,
stripes 0–6 can switch to the next line while stripe 7 keeps serving the
current beat through backpressure. Sixteen replicas of the shared LUT pair
provide one address per VXM lane without a multiport memory. The price is
sixteen physical copies and unused capacity at the ends of pages.

## Memory verification

The standalone [VCS test](../uvm_tb/vcs/native_sram/tb.sv) sweeps **one**
32,768 × 144 bank in page-interleaved order, all 3,072 loaded parameter
lines, 16,400 lane lookups and 17,480 DMA observations. Every chip holds
beat 7 for four cycles. This checks the synchronous data path independently
of the compiler and model weights. The IHP test uses the SG13G2 2048 × 64
hard macro's functional wrapper and core. The ASAP7 test uses the external
2048 × 39 model. The former has physical GDS and LEF views. The latter is
a predictive model. Neither test includes layout delays.

For `groq_native_params`, DC X-2025.06-SP4 kept **80** SRAM instances through
mapping (8 × 2 pages × 4 width slices plus 16 LUT replicas). Formality
X-2025.06 verified **5,784** points with **zero unmatched** after removing
a redundant page register on each single-page LUT. Both designs treat the
same SRAM interface as a black box. Logic uses class.db at a relaxed 100 ns
constraint. The proof does not establish memory contents, GHz operation
or equivalence of the complete cluster. DC emitted a name replacement
warning (UCN-4). FM reported the explicit memory boundaries and a checksum
file warning. The receipt independently checks input and SVF hashes.

## Reproduction

Use a fresh absolute `RUN`, one permitted CPU and the existing tool
environment. Set `VIEWS` to the IHP model directory, `ASAP7_PDK` to
the project platform and `GROQ_SYN_ROOT` to the DC installation.
Keep process affinity and tool thread limits consistent across runs.
The recorded node02 run used CPU 61 shared with existing work, one
worker, one library thread and no GPU. Wall time is not a performance metric.

```bash
set -eu
flow=synth/dc_fm_openroad
mkdir "$RUN"
taskset -c "$OR_CPUS" bash uvm_tb/vcs/native_sram/run.sh "$RUN/memory"
bash "$flow/run_native_banked_lec.sh" "$RUN/params" groq_native_params
python3 -B "$flow/native_bank_receipt.py" "$RUN/memory" "$RUN/params"
```

## Outer program memory

[IMEM receipt](native_imem_measured.json) · [RTL](../rtl/groq_native_imem.sv)

The ICU still owns the eight program counters. Each 144-bit slot uses its
own synchronous bank, with 16 pages of 2,048 rows and four 39-bit slices
per page. That is **512 macro instances**, with 4.5 MiB of logical data.
A host write of slot zero clears all seven peers in the same row. Later
slot writes only change the selected bank. The next fetch uses the current
PC during matrix and output stalls. It advances on an ordinary issue or
the last delay tick and holds on HALT. This lockstep profile accepts NOP,
NOP_DELAY and HALT. The standalone ICU supports additional operations.

On node02, DC retained 512 instances before and after mapping.
Formality verified **29,235 compare points** with zero unmatched compare
points and zero unmatched primary inputs or macro outputs. Its separate
unread category reported 72 reference points and zero implementation
points. The 512 SRAMs are explicit black boxes on each side. The proof
compares synchronous RTL with its mapped logic. Behavioral compatibility
with the previous asynchronous issue schedule needs a program replay.

The first launcher expected twice the actual number of pages. It stopped
after DC. After correcting the count, the rerun verified the hashes of
the saved inputs, reused the completed netlist and SVF and ran Formality.
DC emitted signedness, parameter and name-conversion diagnostics.
The measurements exclude layout and timing closure.

```bash
bash "$flow/run_native_banked_lec.sh" "$RUN/imem" groq_native_imem
python3 -B "$flow/native_bank_receipt.py" --imem "$RUN/imem"
```
