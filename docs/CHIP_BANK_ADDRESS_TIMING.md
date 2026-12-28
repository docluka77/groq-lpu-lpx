# Shared memory address control at 1200 ps

The largest decrease in TT violations in this series came from the
control inputs shared by IMEM and FIFO launches. On the default engine,
the [IMEM sibling change](IMEM_GRANT_TIMING.md) followed by this change
takes the number of failing TT core endpoints from 11,161 to 6,617.
Worst slack still belongs to DOT. **Neither mapping meets 1200 ps.**

## Two controlled pairs

The first pair starts with the sibling tap on the [F map](CHIP_FIFO_TIMING.md).
The second starts with [J](DOT_CSA_MEMORY.md), which includes the
optional DOT carry-save reduction and the two FIFO changes. Each pair
uses its own raw and buffered netlists. The design, clock, libraries,
reset handling and all other loads are fixed within each pair.

| Core setup | Sibling | Sibling + address | J | J + address |
|---|---:|---:|---:|---:|
| TT WNS (ps) | −943.3392 | −943.3392 | −777.6227 | −777.6227 |
| SS WNS (ps) | −2025.0275 | −2025.0275 | −1715.8754 | −1715.8754 |
| TT failing | 9,808 | 6,617 | 11,484 | 11,029 |
| SS failing | 33,920 | 33,920 | 33,980 | 33,980 |
| TT negative sum (ps) | −469,245.3714 | −358,703.9134 | −681,010.9104 | −545,372.4196 |
| SS negative sum (ps) | −13,529,056.9368 | −13,319,169.1032 | −14,014,749.7947 | −13,804,760.5722 |
| Timed endpoints | 87,180 | 87,180 | 87,177 | 87,177 |

At each corner, 5,756 endpoints improved on the sibling map and 5,760
on J. Neither address change reduced setup slack at any core endpoint
at report precision. Compared with F before the two changes, the
default-engine result reduces TT failures by 4,544 (40.71%) and SS
failures by 18. TT and SS negative sums decrease in magnitude by
33.78% and 2.44%. The earlier sibling tap alone reduced slack on
18 endpoints per corner. The no-loss observation applies only to the
incremental address step.

Keep both variants for placement studies. The default DOT variant has
the smaller aggregate deficit. J with the same address change has
165.7165 ps more TT and 309.1521 ps more SS margin on the worst path.
Its worst path still runs from `dot_act_scale_i[6]` to the sum register
driven by `tree_sum_comb[13]`. The candidate has three fewer physical
sign copies. No cross-map endpoint correspondence is assumed.

## Pin selection

In both mappings the west and east instances each have four reduced
banks. The address drivers on banks 1 and 2 are OA31 gates. Their B1
inputs are fed by OR2 gates on the control path. A BUFx5 followed by
a BUFx10 originally drove each of the selected OR2 B pins. The
[generator](../synth/dc_fm_openroad/chip_bank_address_tap.py) moves
these loads from the leaf to its parent, three address bits for each
of four distinct control roots. Banks 0 and 3 have a different logic
structure and are untouched. No polarity, Boolean function, number of
registers, number of buffers, latency, arbitration, issue interval or
software scheduling change is involved. The selector requires the
expected 12 unique inputs and rejects a mismatched topology.

## Fixed launches and remaining failures

All four searches use the exact launch pins and target sets saved
in the respective predecessor runs. The named IMEM start is fetch
slot 1, row hit 2. The FIFO start is binary read pointer bit 2.

| Worst slack (ps) | Sibling | Sibling + address | J | J + address |
|---|---:|---:|---:|---:|
| IMEM TT | −59.1636 | −35.0067 | −40.8920 | −35.9625 |
| IMEM SS | −689.5999 | −653.8970 | −660.5244 | −659.3391 |
| FIFO TT | −86.5368 | −62.3799 | −84.8962 | −65.1079 |
| FIFO SS | −744.9342 | −708.4688 | −742.4844 | −709.9553 |

The default variant removes 3,026 TT failures from the 12,935-point
row-hit search and 3,272 from the 21,222-point FIFO search. Their
endpoint sets overlap. The selected west and east IMEM examples on
that chip still have +1.7083/+7.1499 ps TT and −602.6276/−592.8189 ps SS.
The additional benefit is elsewhere in the endpoint set.

On J, the west and east IMEM examples improve to +38.5102/+40.4806 ps
TT and −541.9448/−539.5129 ps SS. The unnamed example still fails
both corners at −16.7351/−624.7353 ps. At the fixed launches the
address step clears 428 TT row-hit and 455 TT FIFO failures.

The [global launch classification](../synth/dc_fm_openroad/group_chip_slacks.py)
groups winning launches by register signal label. On the default
variant, FIFO read pointer labels account for 5,634 TT and 20,775 SS
failures. IMEM row-hit labels account for another 10,104 SS failures.
Those two groups represent 91.0% of the SS failures. On J with the
address change they account for 20,777 and 10,170 SS failures,
respectively. These labels identify a register associated with
the launch. Each path may cross several modules. DOT limits worst slack despite the larger number
of memory control violations.

## Verification boundary

The same reduced single-superlane FF-storage chip and predictive ASAP7
RVT libraries were used for all four columns. This is OpenSTA 2.6.0
before placement, with ideal clocks and zero wire RC. The input SDC
digest starts with `c88c96fd`. TT/SS core hold remains
+42.3979/+62.6402 ps. Both host groups pass. Neither corner reports
a slew, capacitance, recovery or removal failure. The reset checks
cover 63,069 pins for the default mapping and 63,066 for J per corner.
Each new map collapses byte-for-byte to its own raw Yosys netlist.
Formality X-2025.06 buffer comparisons pass for 584,441 sinks on
the default map and 579,006 on the trial. This verifies the fanout
changes only. Full-chip RTL-to-gate equivalence remains outstanding.

No RTL or compiler files change at this step. Engine simulations and
the standalone DC proof have the scope recorded in the [DOT trial](DOT_CSA_TIMING.md).
The 96 flow tests include seven address-selection tests. No fresh
48-suite or post-layout simulation is attributed to a buffer edit.
Placement may increase wire load on parent taps. Do not interpret
these results as routed timing, measured frequency or silicon data.

## Replay

Use independent output trees for the two mappings. Reproduce either
the [sibling](IMEM_GRANT_TIMING.md#replay) or the
[J](DOT_CSA_MEMORY.md#replay) experiment first. Retain the original
`raw`, SDC, tree diagnostics, PDK and environment. Use CPU 17 for the
default variant and CPU 16 for J on the original WSL 2 host
HC-202609011030, or choose a single available CPU per workflow.
The local runs used one math thread per flow and no GPU.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
# Default chip
before="$OUT/imem_sibling"
previous="$OUT/fixed_sibling"
# For the separate J replay use these instead
# before="$OUT/csaJ"
# previous="$OUT/fixedJ"
d="$OUT/address"
mkdir "$d"
net=groq_lpu_chip_top_mapped.v
python3 -B "$f/chip_bank_address_tap.py" "$raw" "$before/trees/$net" "$before/groups" "$d/trees"
eco="$d/trees/$net"
bash "$f/run_chip_group_sta.sh" "$eco" "$OR_REPLAY_SDC" "$d/groups"
python3 -B "$f/check_chip_census.py" "$eco" "$d/groups" >"$d/census.log"
bash "$f/run_chip_map_sta.sh" "$eco" "$d/dual"
bash "$f/run_chip_trees_lec.sh" "$raw" "$eco" "$d/buffers"
python3 -B "$f/check_chip_resets.py" "$d/dual" "$raw" "$d/buffers" >"$d/resets.log"
python3 -B "$f/group_chip_slacks.py" "$eco" "$d/groups" >"$d/attrib.json"
python3 -B "$f/chip_setup_delta.py" "$raw" "$before" "$d"
python3 -B "$f/repeat_bank_launch.py" "$previous" "$d" "$OUT/address_paths"
```

The [measurements](../synth/dc_fm_openroad/ppa_measured.json) under
`chip_bank_address_tap` include the exact 12 taps for each map,
source and result digests, all clock groups and fixed-launch results.
The local archive `close_faffb61` uses `bankF`, `bankJ`, `launchF`
and `launchJ` for these four output directories.
