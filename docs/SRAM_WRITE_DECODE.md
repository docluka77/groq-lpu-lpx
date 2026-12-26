# Eight-row SRAM write decode experiment

**Keep the production row write logic.** The candidate improved the
standalone probe on one mapping pair, but both targeted chip paths
lost slack. The chip RTL remains the version measured at
[`426ed1b`](NIM_PRESELECT.md#chip-timing-after-nim-preselection).
The rejected change is stored as a [small patch](../synth/dc_fm_openroad/sram_row_decode_trial.patch)
outside all file lists.

## Motivation and outcome

The inferred 8×72 array originally writes a dynamically selected row
unless repair redirects the access to the spare. The trial computes
a write select per fixed row using functional, March and repair addresses.
It keeps the original spare write, read timing, power, reset and mask
logic. The other depths and hard-macro branches stay unchanged.
All comparisons below use predictive ASAP7 at 1,200 ps.

| Standalone SRAM | TT reference | TT trial | SS reference | SS trial |
|---|---:|---:|---:|---:|
| Worst setup, MBIST enable (ps) | +64.4651 | +139.4911 | −477.0189 | −369.4908 |
| Address (ps) | +633.3963 | +486.5984 | +392.1262 | +149.5530 |
| Repair address (ps) | +653.3423 | +568.6398 | +422.4074 | +293.1585 |
| Chip enable (ps) | +400.1834 | +618.3774 | +42.5999 | +357.2930 |
| Write enable (ps) | +391.4773 | +599.6513 | +23.8798 | +328.9556 |

The standalone mapped area increased from 453.56922 to 456.68934 µm².
The [known ordering variation](SRAM_MARCH_RETENTION.md#mapping-repeatability)
limits comparisons of individual Yosys maps. The earlier procedural
version had SS setup −715.9094 ps. The version decoding the selected
address reached −674.5992 ps. The first function-based candidate used
implicit references to five signals and failed Formality input processing
with FM-089. The final version passes those signals explicitly. Only
the final version was evaluated in the complete chip.

| Chip path through | TT reference | TT trial | SS reference | SS trial |
|---|---:|---:|---:|---:|
| ICU enable (ps) | −93.7944 | −118.5252 | −740.9033 | −777.9858 |
| MBIST enable (ps) | +227.4186 | +206.7894 | −262.9944 | −298.1918 |
| Product inputs (ps) | +49.1390 | +50.2978 | −538.0881 | −536.6497 |
| Reduction (ps) | −91.3909 | −97.6760 | −766.6353 | −772.0000 |

SS row setup deteriorated from −30.0324 to −94.5498 ps. There were
still 17 failing row inputs and 6,157 failing product inputs. SS
telemetry was unchanged at −244.2629 ps. The trial retained positive
recovery and removal slack across 61,162 core reset pins at both corners.

On the trial SS path, bit 2 of the west bank 2 address already
arrives at 1,406.4673 ps at `_0947063_/Y`. It then passes through
`_0961186_` comparing against `csr_repair_addr_w[2]` at 1,595.5723 ps,
and reaches register `_0962676_`. The preceding map had bit 0 of the
same bank address at 1,398.3960 ps. Local row decoding has left the
late shared address and the repair comparison on the critical path.
The next experiment should separate the address needed for an accepted
write from the read/idle selection, including the spare path.

The chip has one Superlane and reduced FF storage. Mapped area before
ties rose from 103,743.31932 to 103,896.51138 µm². The trial netlist
contains 785,568 emitted cells plus 19,081 buffers. Structural removal
recovers the original map. The buffer tree Formality cut has 1,487
inputs and 247,708 outputs. Both netlists use the same SDC for 753 core
outputs and the same buffer insertion settings. The directed OpenSTA
checks exclude placement, clock tree and wire RC. Full RTL-to-gate
chip equivalence and routed WNS remain open.

## Functional evidence

- [The state miter](../formal/sram_write_check.sv) covers 732 state bits
  and 78 output bits. Three SAT checks compare reset with common unreset
  data, current outputs with equal state, and one transition from any
  common state. They retain both saved-read flags even when invalid.
  Four mutations expose isolated array ECC, spare ECC, saved-valid and
  saved-bad mismatches with no immediate output divergence. These are
  two-state sampled-edge results.
- [The four-state VCS bench](../uvm_tb/vcs/sram_row_control/write_fourstate.sv)
  independently predicts the physical destination. Each revision passed
  699 cycles with 618 reads, 62 writes and 66 complete row audits. It
  explicitly drives X/Z into repair, normal address, controls, masks and
  data. Separate March tests retain unknown-enable and sleep coverage.
- Each revision passed the original 7,007-cycle row test. The candidate
  also passed 162 pause sweeps, 81 with injected faults, and depth tests
  at 1, 7, 8, 256, 1,024 and 2,048 rows for inferred, masked ASAP7 and
  compact ASAP7. The final 8×72 mapped candidate passed a gate trace and
  Formality with 814 points and zero unmatched points. The legacy March
  proof was rerun separately with all four checks passing.

## Provenance and replay

The archive is `/home/ubuntu/groq_runs/recovery_e5565ee/rowwr01`
on WSL 2 Ubuntu 24.04 host `HC-202609011030`. CPU 17 ran the trials
sequentially, with separate decode work on CPU 16. Tools were Verilator
5.054, VCS X-2025.06-SP1, Yosys 0.53+81, Formality X-2025.06 and
OpenSTA 2.6.0. The map took 16 min 58.71 s and peaked at 4,826,052 KiB.
No GPU was used. `run_sram_march_probe1` through `4` retain development
trials. `check2` contains the FM-089 failure and `check4` the accepted
functional checks. The independent wrapper run in `wrap4` reproduced
both pre-ABC and mapped netlists byte for byte. The first tree launcher passed an empty netlist
path and failed before reading the map. The corrected launcher checked
the original inputs before using the same map. See `mapG`, `treesGT`,
`proofGT`, `dualGT`, `rawGS` and `pairedGT.json`.

Use a fresh detached worktree of this commit with the
[Linux setup](WSL_RECOVERY.md), an available CPU in `OR_CPUS` and
a new absolute output path in `run`. The guard pins the unmodified
macro before applying the zero-context patch to this disposable tree.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
echo '0c00226e1574453f81441d876e4078a47b377bebc981cf7a3b8f908b1a60aa5d  sram_ip/groq_sram_macro_sp.sv' | sha256sum -c -
git apply --unidiff-zero "$f/sram_row_decode_trial.patch"
echo '9caee193c60df4859c45c9bb5e7759652fa622d763104c3efca10e8cfff80a1b  sram_ip/groq_sram_macro_sp.sv' | sha256sum -c -
taskset -c "$OR_CPUS" bash "$f/run_sram_write_check.sh" "$run"
```

For the full chip, follow [the map procedure](KV_CHIP_TIMING.md#provenance-and-replay)
with the trial tree, reusing the reference SDC on both STA invocations.
