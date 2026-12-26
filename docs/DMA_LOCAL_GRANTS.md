# Local DMA write grants

The reduced LPX chip initially selected an east SRAM write using a
shared grant that also carried the west instruction conflict. The new
[DMA controller](../rtl/groq_pcie_c2c_dma.sv) builds three requests
before bank arbitration arrives. Unicast observes its own busy input.
Broadcast still requires both sides in the same cycle. Descriptor
admission, IMEM writes, payload parity, ready, retirement, all
sequential logic and the 144-bit issue schedule are unchanged. An
unknown target uses the original expressions to preserve X/Z behavior.

## Measured chip result

S is the [corrected chip](DOT_SCALE_TIMING.md). GA changes the DMA
source alone among the 32 hashed mapping inputs. Both runs use the
same single-superlane, reduced-memory top, predictive ASAP7 TT and
SS libraries, 1200 ps SDC, ideal clocks, zero interconnect RC and
buffer policy. These measurements precede placement.

| Metric | S | GA | Change |
|---|---:|---:|---:|
| Core setup WNS TT (ps) | −986.5133 | −963.3474 | +23.1659 |
| Core setup WNS SS (ps) | −2114.5181 | −2066.3027 | +48.2154 |
| Core negative endpoint sum TT (ps) | −1,332,967.8835 | −910,203.5971 | +422,764.2864 |
| Core negative endpoint sum SS (ps) | −15,993,108.0850 | −14,892,403.5949 | +1,100,704.4901 |
| Core setup violations TT | 12,499 | 11,822 | −677 |
| Core setup violations SS | 33,946 | 33,938 | −8 |
| Mapped instances | 784,558 | 784,712 | +154 |
| Inserted buffers | 45,529 | 45,544 | +15 |
| Area before ties (µm²) | 112,061.23848 | 112,086.81180 | +25.57332 |

GA's global worst path at both corners goes from `csr_dot_mode[2]`
to the register driven by `tree_sum_comb[28]`. It does not pass through
the DMA. Remapping can change unrelated logic. The named DOT captures
actually lose 4,369.2093 ps TT and 12,632.8986 ps SS in total negative
slack. The main benefit is in the broad population of memory paths.
Both core groups still fail setup.

| Directed setup search | TT slack (ps) | SS slack (ps) | SS change (ps) |
|---|---:|---:|---:|
| MBIST | +315.7300 | −129.8349 | +57.0161 |
| ICU | −70.4325 | −716.0719 | −13.1888 |
| MXM product | +53.9455 | −529.9619 | −0.9453 |
| MXM reduction | −68.1598 | −712.1117 | +0.7532 |
| Telemetry | +217.0385 | −225.7277 | 0.0000 |

Core hold stays at +42.3979/+62.6402 ps TT/SS. Host setup and hold
are unchanged. No max-transition or capacitance violations were
reported. Recovery margins are +958.8325/+845.9998 ps and removal
margins are +133.3149/+201.4131 ps. All 87,536 DFF data pins are
accounted for, including 40 constants and eight Gray CDC exclusions.
The buffer insertion cut passed 584,451 Formality comparison points.
That cut does not prove the original RTL against the entire netlist.

## Which startpoint wins

The [directed search](../synth/dc_fm_openroad/row_grant_paths.py)
uses the worst core launch per endpoint, identifies register labels
within each map, then checks example paths against OpenSTA detail.
S's worst row examples traverse a KV hit, `dma_w_bank_blk`, DMA
payload ready, east DMA write enable and east bank 2 address bit 2.
The timing query cannot establish that every combination of control
states is reachable. No timing exceptions were added.

| Winning launch family | S failing TT | GA failing TT | S failing SS | GA failing SS |
|---|---:|---:|---:|---:|
| IMEM row hit | 11,644 | 113 | 30,913 | 10,099 |
| AXI FIFO binary read pointer | 0 | 10,849 | 0 | 20,798 |

The GA row examples move to different logic. The zero FIFO counts
in S initially hide a second problem. The original report contains
only the worst launch to each endpoint. We reran a separate search
from the flip-flop associated with `rd_bin_next[2]` in each netlist,
allowing every core endpoint. This exposes paths even if another
source dominates that endpoint.

| Fixed bit 2 to all 21,222 reachable endpoints | S | GA |
|---|---:|---:|
| TT worst slack (ps) | −67.6312 | −131.9094 |
| SS worst slack (ps) | −708.7940 | −809.4681 |
| TT failing endpoints | 9,789 | 10,850 |
| SS failing endpoints | 20,862 | 20,865 |
| TT negative sum (ps) | −310,951.1297 | −663,141.4725 |
| SS negative sum (ps) | −9,883,871.9989 | −10,750,728.3765 |

These sets overlap the global paths. Do not add these sums to the
global totals. The S example traverses payload data bit 34, parity
bit 4, east write enable and bank 2. The GA example traverses parity
bit 13 and west write enable to bank 1. The separate search shows
that the FIFO cone regressed in addition to becoming more visible.
The gain on the aggregate setup objective warrants retaining GA.
Parity and SRAM address selection remain targets for follow-up.
The controller continues to check every payload before a write.

## Verification

* The [extraction script](../synth/dc_fm_openroad/extract_dma_grant.py)
  checks the frozen reference hash and limits the source change to
  the SRAM grant logic. Two Yosys SAT comparisons cover arbitrary
  binary controller inputs and state, including an independent
  blocking, parity and handshake contract. Two witnesses were found.
  Removing the opposite-side interlock from a broadcast produces
  the required partial-write counterexample.
* A VCS X-2025.06-SP1 differential sweep covers all 262,144 combinations
  of nine four-state control bits, including 512 binary cases.
  These are control vectors with a parity stimulus. They do not
  exhaust all four-state data and state bits.
* Formality X-2025.06 compared the complete DMA RTL against `a01898d`
  directly at address widths 3 and 16. All 833 and 859 points passed
  with no unmatched points. This is a module-level RTL comparison.
* Raw Verilator `-Wall` passed for both CDC parameters. The software
  self-test, 7/7 chip cases, 6/6 program-cluster cases and the DMA
  case passed. The dedicated fault case failed with its expected
  tag. The arbitration tests exercised 15 beats, 14 stalls, two
  parity errors, two KV denials and 26 host readbacks across both sides.

All data comes from WSL Ubuntu 24.04 host HC-202609011030. Physical
jobs and chip tests used logical CPU 16. The additional FIFO query,
module proofs and direct arbitration tests used CPU 17. CPU 17 also
served an ongoing decode regression. No elapsed-time comparison is
made. The DMA inputs of the first module checks are identified by
their inner source manifests. The outer host notes initially hashed
the DOT file. The module checks were rerun from the release tree with
the DMA source recorded at both levels.

## Replay

Use a full checkout with the `a01898d` reference object, an absolute
`ASAP7_PDK`, one available CPU in `OR_CPUS` and a fresh absolute
output directory `OUT`. The VCS runs require the project test assets.
Keep generated data outside the checkout.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
mkdir "$OUT"
bash "$f/prove_dma_grant.sh" "$OUT/proof"
bash "$f/run_dma_grant_xz.sh" "$OUT/proof" "$OUT/xz"
for w in 3 16; do
  bash "$f/run_dma_grant_fm.sh" "$OUT/fm$w" "$w"
done
bash "$f/run_mem_claim.sh" "$OUT/arb"
bash "$f/run_step0.sh" "$OUT/step"
python3 -B uvm_tb/vcs/run.py --jobs 1 --out "$OUT/uvm" lpx_mxfp8_dma prog_cluster
```

Use the [chip flow](DOT_PRESELECT.md#replay) on the S and GA trees
with the same SDC and tree policy. For each, pass its buffered
`NETLIST` and its full `GROUPS` results to the new search in the
GA checkout. The numbered FIFO bit must resolve uniquely and every
reported restricted path must start there.

```bash
bash "$f/run_row_grant_sta.sh" "$NETLIST" "$GROUPS" "$OUT/directed"
```

See `dma_local_grants` in
[ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json).
Local logs under `/home/ubuntu/groq_runs/recovery_e5565ee/dot01` use
`dmaG_*` for the final module comparisons, `dma_arb1`, `stepGA`,
`uvmGA`, `mapGA`, `treesGA`, `groupsGA`, `dualGA`, `bufproofGA`,
`rowS`, `rowGA`, `rdS` and `rdGA`. The last two include the fixed
FIFO launch. Neither the physical estimates nor the RTL checks
establish detailed routing, silicon frequency or production readiness.
