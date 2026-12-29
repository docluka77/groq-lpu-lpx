# From a 144-bit word to a second chip

[简体中文](README.zh-CN.md) · [Project](../../README.md) · [PDF](stream-program.pdf) · [Eight editable diagrams](architecture.drawio) · [Cycle ledger](trace.md) · [Run records](measurements.md)

This study follows **one output of the first QKV projection** through an independently designed processor. The main experiment uses [seed 9103](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/tests.tsv) at [`8566f04`](https://github.com/docluka77/groq-lpu-lpx/tree/8566f0448f83d63ff3b850439c67c897e73e0e3b). Its 144-bit encoding, opcodes and cycle counts describe this RTL. The [research context](../../README.md#research-context) separates the public architecture from these implementation choices.

<a name="spatial"></a>
## 1. The spatial pipeline

[![Eight positions share a bidirectional stream fabric](01-spatial.svg)](01-spatial.svg)

Read the top row as **physical order in the RTL**. The lower row follows a single data dependency. The eight positions issue from separate instruction memories. A token can cross the switch or instruction controller even when that position issues no data operation. The SXM and ICU positions each have only two valid words in this program, a delay and a halt.

[Position numbers](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_pkg.sv) · [Integration](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_lpu_top.sv) · [One-hop registers](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_stream_fabric.sv)

<a name="schedule"></a>
## 2. Schedule before encoding

[![A static schedule becomes 64 instruction images](02-compiler.svg)](02-compiler.svg)

The [workload builder](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/prepare.py) uses one 4 × 64 integer activation matrix for three separate products with Stories260K layer-0 weights. They cover 128 QKV rows, 64 output-projection rows and 128 rows of the concatenated gate/up matrix. Reuse makes the three schedules comparable. This benchmark does not chain the projections into an autoregressive model.

The [compiler](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/compiler/groq_model_compiler.py) checks stream availability, destination contention and SRAM access before compression. Of 17,472 possible entries in the unrolled time grid, 6,408 are non-NOP entries. Loop control and delay words change the count. The [assembler](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/compiler/groq_assembler.py) round trip compares all 6,592 compressed words. The deepest of 64 programs needs 215 entries. PC 2 on MXM W repeats while the row pointer advances from 0 to 15. A repeated trace tag can therefore differ from the actual cycle.

[![Six operations on the path to one readback](03-decode.svg)](03-decode.svg)

At t30 the NIM word has `src_stream_a = 10011₂`. The high bit selects west and the low four bits select channel 3. The destination chip is in `imm16`. A local stream destination uses a separate direction bit. The t42 and t43 words belong to chip 1. All six 36-digit words are [copyable in the ledger](trace.md#words).

[![Eight program counters across 273 cycles](04-issue.svg)](04-issue.svg)

Each colored mark means the valid signal was high at the sampling edge. The right margin totals **884** valid samples for chip 0. For every valid word on chips 0 and 1 the observed PC selected the identical 144 bits in the loaded image. [All 273 cycles](trace.md#cycles) include empty slots.

<a name="matrix"></a>
## 3. Matrix arithmetic

[![A second bank loads while the first supplies weights](05-banks.svg)](05-banks.svg)

In this [INT8-only configuration](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_mxm_slice.sv), each of the two engines holds two banks of 16 rows. The west engine executes against B0 at t23. Row writes to B1 start at t24, the swap at t71 makes it active, and the next execution at t73 reads B1. A new matrix operation can enter each cycle. The first four west operations here are six cycles apart. Byte-plane II and matrix issue spacing measure different things.

[![The first 256 weights and their activation vector](06-matrix.svg)](06-matrix.svg)

The input vector comes from MEM W bank 1, row 0. Weight rows come from bank 0, rows 0–15. The heatmap annotates each signed byte. Read down a column for the weights of one output. At row 9, `23 × (−121) = −2,783`. Row 14 contributes `(−52) × (−63) = 3,276`.

[![Sixteen products reduce to one signed delta](07-reduction.svg)](07-reduction.svg)

At t24 the 16 product registers contain signed 16-bit terms. Sign extension precedes all four levels of 20-bit addition. The figure recomputes intermediate nodes in RTL order and checks the root against the sampled delta. The previous clear makes the old accumulator zero. At t25 its new value is `0xFFFFFD95`. The low byte alone would be −107 as INT8, losing the true value −619.

<a name="vector"></a>
## 4. Three jobs for the vector lanes

[![One snapshot supplies three consecutive byte planes](08-vector.svg)](08-vector.svg)

The [vector unit](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_vxm_slice.sv) receives the selected 512-bit snapshot. In ACC_BYTE mode opcode 9 selects a byte from each accumulator. The first request also checks W1 valid. A snapshot-only request can reuse the value without a fresh token. Immediate bits 10, 9 and 8 select snapshot-only operation, east versus west, and accumulator use. Bits 6–5 select the byte here. At t29 the source switches to the east engine.

[![Halfway cases in the signed INT8 quantizer](17-rounding.svg)](17-rounding.svg)

With precision code 3 the same opcode scales and rounds. Thirteen instructions in seeds 9105 and 9106 supply 208 lanes, including six exact ties. For −272 the arithmetic right shift gives −9 with remainder 16. The odd quotient increments to −8. The byte output then clips to the signed INT8 range. The accumulator path retains the original quantizer input.

[![Sixteen lanes share the same SwiGLU instruction](18-swiglu.svg)](18-swiglu.svg)

At t77 of seed 9105 lane 6 receives 126 and −128. For magnitude m, the SiLU correction is the nearest integer to `m / (1 + exp(m/64))`. Subtracting 15 from 126 produces 111. Multiplication by −128 and an arithmetic right shift of six yield −222. The t78 output is `0x80` on the byte path and `0xFFFFFF22` on the INT32 path.

<a name="fabric"></a>
## 5. Two directions and one transfer

[![Where the first token meets each consumer](09-fabric.svg)](09-fabric.svg)

A source ID in 0–15 selects an eastbound channel. IDs 16–31 select a westbound channel. A token injected at t appears at the neighbor at t+1. At t26 W1 reaches S3, while a fresh W3 token starts from S3 at t27. Both carry the same first plane. The NIM instruction explicitly reads W3 at t30.

[![Eight senders rotate three planes across eight receivers](10-cluster.svg)](10-cluster.svg)

The [cluster](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_dragonfly_8chip_cluster.sv) selects a valid sender for each destination. This program maps c to (c + 1) mod 8. The permutation describes traffic on the switch, independent of physical topology. The bench models PCS frames and a timestamp sideband. It does not measure serial-link bandwidth.

[![Twenty-seven cycles from SRAM read to peer data](14-flight.svg)](14-flight.svg)

Cycle numbers are sampled **before the rising-edge state update**, starting at t0 when execution is enabled. The program issues SEND at t30, the frame is visible at t31 and [deskew](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_nim_realsync.sv) releases it at t34. E0 reaches S7 at t42. At t43 the memory writes bank 1 row 1 while reading bank 0 row 0. W15 returns the latter at S6 at t45. The monitor taps that channel at S6. MXM E performs no second multiply for this readback.

<a name="link"></a>
## 6. Frame integrity and replay

[![What travels beside the 128 payload bits](11-frame.svg)](11-frame.svg)

The [PCS](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_c2c_serdes_pcs.sv) computes CRC16 from 16 raw bytes in lane order followed by the low and high metadata bytes. Initialization `FFFF`, polynomial `1021` and bytes `40 10` after the first payload give `FB02`. The timestamp travels separately. The example shows the XOR mask recovered from the raw and wire values.

[![A corrupted frame returns in the next free slot](12-recovery.svg)](12-recovery.svg)

Seed 9102 injects errors on an II=2 schedule. At t168 the final wire byte changes from `6B` to `6A`. RX rejects the frame. At t169 the next slot accepts its replay. The corrected payload reaches deskew release at t171 and readback at t182. All eight injection cycles have a following free slot. This result does not bound recovery under continuous traffic.

<a name="result"></a>
## 7. The boundary between RTL and software

[![Four signed fragments reproduce one PyTorch output](13-reconstruct.svg)](13-reconstruct.svg)

Each 16-term INT8 dot product fits in signed 24 bits. The host joins the three bytes per lane, sign-extends, then sums four K shards. For the first output the four terms give `−619 + 875 − 7990 + 14360 = 6626`. The [stock checker](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/check.py) and a separate reconstruction from observed ports agree with all 1,280 PyTorch int64 outputs per run. The four checks repeat identical inputs under different schedules or fault conditions.

<a name="rate"></a>
## 8. What the cycle counts measure

[![The same 960 readbacks in 93 fewer cycles](15-throughput.svg)](15-throughput.svg)

The II=1 program returns five bursts of 24 consecutive readback cycles. Each active cycle contributes eight 128-bit words. The total rate is `960 / 273 = 3.516` words per cycle, including startup and gaps. The II=2 dual schedule takes 366 cycles. The schedules also differ in bank use and overlap, so the 93-cycle gain belongs to the whole schedule. No token rate or achievable clock is implied.

<a name="power"></a>
## 9. Energy over the same work

[![Higher MXM power, lower energy per program](16-energy.svg)](16-energy.svg)

Each isolated netlist replays its own chip-0 vectors at 10 ns per cycle. The shorter dual schedule raises mean MXM W power, yet the time factor dominates. The [component table](measurements.md#gate) gives internal, switching and leakage values, checks and limitations. The historical [299.530 mW vectorless estimate](../atlas/README.md#route) uses a different top and methodology. Neither result measures silicon.

[Reproduction record](measurements.md) · [Read back the word trace](trace.md) · [Return to the project](../../README.md)
