# Predictive ASAP7 SRAM byte enables

## Defect and scope

The `fakeram7_2048x39` Verilog model has one write enable. The old pair
wrote all 72 meaningful bits of the primary word, even if the caller had
masked a byte. The spare used the correct per-byte gates. At `164467d`
and `c0a1398`, the [raw port test](../uvm_tb/vcs/sram_row_control/mask.sv)
failed **511 of 512** primary-row masks and passed all 512 spare masks.
With mask 0x001 the low byte was 0x2D when 0xD2 should have been retained.
The test checks only valid reads and reinitializes the word before each
mask. The two chip instances already request full writes.

The correction applies under `SYNTH_ASAP7_SRAM`. Each supported memory
contains up to 2,048 addressable 72-bit words. It uses the same synchronous
read and write edges as before. The external model specifies useful read
data on valid cycles. Invalid cycles may be X, except for the specified
clamp during sleep.

| Binding | Per 72-bit word | Write policy |
|---|---:|---|
| Default ASAP7 | 9 macros | Bits 7 through 0 of each macro hold one byte. Masked lanes have both CE and WE low on writes. All nine read together. |
| `ASAP7_FULL_WORD_ONLY=1` | 2 macros | 39 + 33 bits. Only all-enabled writes can update storage. All-masked is a no-op. A partial request is fatal in simulation and inhibited in hardware. |

[Slice logic](../sram_ip/groq_mem_slice.sv) blocks the entire compact
write before either subword can change. There is no bus error response or
retry, so this mode requires a caller that guarantees whole words.
[Both chip instances](../rtl/groq_lpu_top.sv) tie all sixteen write strobes
low and select the compact binding. The existing `sram` physical preset
also explicitly selects this 16-macro configuration. The macro's address,
byte enables and write data are taken after March arbitration. Reset,
sleep and spare selection inhibit the primary array.

**The guarantee applies to the raw codeword port.** To update an arbitrary
subset of data bytes through SECDED, the caller must supply check bits
for the merged data. The current slice encoder sees the incoming data,
without a read of the previous word. Arbitrary partial *data* writes
through that encoder remain open. No latency, DMA acceptance or VLIW
cycles have been added for a read-modify-write operation.

## Verification

The logs are under `/home/ubuntu/groq_runs/recovery_e5565ee/mask01` on
HC-202609011030, WSL 2 Ubuntu 24.04. One logical CPU was assigned per job
on 16 or 17. Numerical thread pools were set to one with no GPU workload.
Other WSL projects were active. Staged sources were compared byte for
byte against the merged tree. Only the raw RTL and test tooling are in Git.

| Check | Outcome | Log or directory |
|---|---|---|
| VCS X-2025.06-SP1, inferred and masked | Each passed 512 primary and 512 spare cases including all masked | `masks02` |
| Compact mode | Full writes and no-ops passed. A separate illegal strobe triggered the expected fatal. With `SYNTHESIS` defined, all 1,024 RTL cases checked full writes or inhibited updates | `masks02/compact`, `compact_hw` |
| [SAT miter](../formal/sram_mask_check.sv), Yosys 0.53+81 | 3/3 per binding, checking addressing, reset from arbitrary shared data and one-step preservation | `release_proof` |
| Repeated retention | All three bindings passed depths 1, 7, 8, 256, 1,024 and 2,048. Each completed 12 sweeps with 33,440 interrupted reads and checked 12 cancellations or resets | `release_depth` |
| VCS/UVM 1.2, external compact model | Chip 6/6, cluster default 6/6 and INT8 6/6 | `release_reg` |
| Default inferred storage | Same 18 cases passed, both original CDC lint settings and server self-test passed. All six execution tuples and 21 files matched the compact run. Stories260K full layer 569 cycles and three commits | `merged` |
| March recheck, inferred 8×72 | Four SAT checks passed. DC X-2025.06-SP4 with native SVF and Formality X-2025.06 passed 810 points. Yosys to Formality passed 814 points on both observed candidate maps | `merged`, `relative_lec`, `thread_lec` |

The miter uses an independent synchronous 1RW model for eight rows. It
checks the physical address at every port, the assembled storage and
spare, valid data, clamp and March state. The two-macro proof allows
whole words and no-ops. The nine-macro proof allows all masks. These
proofs exclude the external model's timing checks, X propagation and analog
behavior. There is no full-chip gate equivalence claim.

Verilator 5.054 `-Wall` passed the original inferred builds for CDC 0 and
1. **The extra top-level lint with the external behavioral RAM failed**
on `SPECIFYIGN` and `UNUSEDSIGNAL` for the model's specify block and
notifier (`lint/macro02.log`). The external file and lint policy were
left intact. VCS compiled and ran that model. A staging run initially
missed the `arch_model` Python package before cluster simulation.
The complete input set was restored from the same commit and rerun.

## Measured TT cost

The standalone slice has four banks of 2,048 × 128 data bits, plus
SECDED. These runs map the checked synthesized slice from
`run_sram_mask.sh` and apply OpenSTA 2.6.0 at TT. Core period 1,200 ps,
IO delays 120 ps, driver INVx1, output load 5 fF, ideal clocks and no
interconnect RC. Positive values are setup slack in ps. The compact probe
keeps the enable inputs visible. The chip fixes them low.

| Measurement | Nine lanes per subword | Compact pair per subword |
|---|---:|---:|
| Macro instances in Yosys and OpenSTA | 72 | 16 |
| Cell and macro area (µm²) | 243,136.38312 | 55,260.75892 |
| Worst setup | −2,377.8730 | −2,232.2495 |
| To a macro | −1,895.1125 | −1,354.3827 |
| From a macro | +243.3307 | +257.2213 |
| MBIST enable | −2,377.8730 | −1,754.8713 |
| Byte strobes | +827.2787 | +281.7758 |
| Write data | +585.0516 | +590.6198 |

The worst masked path starts at MBIST enable. The compact path ends at
`stream_out_data[100]`. Both miss setup. The extra 56 macros dominate the
area cost. No floorplan or timing result from the historic 16-macro run
applies to the 72-macro configuration. Mapped Verilog was byte-identical
between `sta01` and `sta03`. An intermediate shell validation edit failed
to parse in `sta02` and was corrected before the final run. OpenSTA
reported timing-group warnings on SIMPLE RVT output ports.

**There is no independent SRAM SS characterization in the recovered
views.** The two Liberty files in the project archive are byte-identical
after normalizing just the library name. Both have nominal 0.70 V and
25 °C. The historical slow result for this SRAM slice mixes SS standard
cells with TT RAM tables. The full-chip FF-storage comparisons use no RAM
Liberty. See the [run hashes](../synth/dc_fm_openroad/ppa_measured.json)
and [March repeatability audit](SRAM_MARCH_RETENTION.md#mapping-repeatability).

## Replay

Use the [WSL setup](WSL_RECOVERY.md#environment-and-replay) and an
available single CPU in `OR_CPUS`. The predictive SRAM input files are
external. Provide `verilog/fakeram7_2048x39.v` and
`lib_unpacked/fakeram7_2048x39.lib` below `ASAP7_PDK`. The timing script
checks for the renamed slow file if present and only runs TT.

```bash
set -euo pipefail
flow=synth/dc_fm_openroad
run=$(mktemp -d "$GROQ_RUNS/masks.XXXXXXXX")
model="$ASAP7_PDK/verilog/fakeram7_2048x39.v"
bash "$flow/run_sram_mask.sh" "$run/mask"
bash "$flow/prove_sram_mask.sh" "$run/proof"
bash "$flow/run_sram_march_depth.sh" "$run/depth"
bash "$flow/run_sram_mask_sta.sh" "$run/mask" "$run/sta"
taskset -c "$OR_CPUS" python3 -B uvm_tb/vcs/run.py --asap7-sram "$model" --jobs 1 --out "$run/normal" chip_commercial prog_cluster
taskset -c "$OR_CPUS" python3 -B uvm_tb/vcs/run.py --asap7-sram "$model" --jobs 1 --out "$run/int8" --mxm-int8-only prog_cluster
python3 -B "$flow/check_mxm_programs.py" "$run/normal/prog_cluster" "$run/int8/prog_cluster"
```
