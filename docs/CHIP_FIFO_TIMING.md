# FIFO read pointer timing on the reduced chip

One direct inverter input on top of the [nine DOT pin changes](CHIP_DOT_LOADS.md)
removed 661 TT setup violations. It reduced the magnitude of the core
negative endpoint sum by 40.47% TT and 8.31% SS. The worst core setup
paths still end at DOT `tree_sum_comb[28]`. **Both corners fail 1200 ps.**

## Controlled comparison

All three candidates use the same one-superlane, reduced-storage
`4ab2e8c` map, predictive ASAP7 RVT libraries, 45,544 inserted buffers
and original 1200 ps SDC. Results use OpenSTA 2.6.0 before placement,
ideal clocks and zero wire RC. The launch host was HC-202609011030,
WSL 2 Ubuntu 24.04. Each job was pinned to one logical CPU with at most
two in use. E ran on 16 and F on 17, with directed queries on the other
CPU. The [measurement file](../synth/dc_fm_openroad/ppa_measured.json)
records reports, hashes and changes from D under `chip_fifo_bypass`.

| Core metric | D, nine direct pins | E, D plus eight DOT pins | F, D plus one FIFO pin |
|---|---:|---:|---:|
| TT setup WNS (ps) | −943.3392 | −943.1771 | −943.3392 |
| SS setup WNS (ps) | −2025.0275 | −2016.5598 | −2025.0275 |
| TT negative endpoint sum (ps) | −909,934.2268 | −909,931.8000 | −541,692.4848 |
| SS negative endpoint sum (ps) | −14,890,717.5703 | −14,890,729.2436 | −13,652,729.4253 |
| TT failing endpoints | 11,822 | 11,822 | 11,161 |
| SS failing endpoints | 33,938 | 33,938 | 33,938 |
| Buffered sink comparisons | 584,442 | 584,434 | 584,441 |

E and F are separate branches from D. E gains 0.1621 ps TT and
8.4677 ps SS in setup WNS but loses 11.6733 ps in the SS negative
endpoint sum. Forty SS endpoints lose margin. E moved the worst TT
start from activation bit 40 to bit 13. F preserves D's worst launches
and reduces the two aggregate deficits by 368,241.7420 and
1,237,988.1450 ps. In each corner, 21,079 of the 87,180 core setup
endpoints gain margin and none lose margin at report precision. Use F for further pre-placement work on the broad
set of failures. Keep E as a separate worst-path experiment. No
combined E+F result is implied.

## What changed at the read pointer

The [candidate generator](../synth/dc_fm_openroad/chip_fifo_bypass.py)
requires both failing directed reports to identify the same binary
read-pointer bit 2 flop, QN net and inverter. It moved only `_0736564_/A`
from `lpx_eco_n16853` back to `_0052829_[2]` driven by `_0740210_/QN`.
This skips two buffer stages before the inverter and keeps the other
loads on their trees. The register itself, Gray crossing, FIFO depth,
parity generation, DMA grants, RTL cycles and compiler schedule remain
unchanged. The cell IDs apply to this flattened map only.

| From the same bit-2 launch | D TT | F TT | D SS | F SS |
|---|---:|---:|---:|---:|
| Reachable endpoints | 21,222 | 21,222 | 21,222 | 21,222 |
| Worst slack (ps) | −131.9094 | −86.5368 | −809.4681 | −744.9342 |
| Failing endpoints | 10,850 | 8,802 | 20,865 | 20,852 |
| Negative sum (ps) | −663,141.4725 | −196,107.1436 | −10,750,728.3765 | −9,404,560.8177 |

The fixed-start query improved every listed endpoint, by 45.3723–49.3072 ps
TT and 64.5335–73.8243 ps SS. The global query keeps only the worst
launch per endpoint. Other starts can still violate after a path from
bit 2 clears setup. This explains why the fixed query clears 2,048/13
violations while the global count falls by 661/0.

| Worst launch among failing endpoints | D TT | F TT | D SS | F SS |
|---|---:|---:|---:|---:|
| FIFO binary pointer | 10,849 | 2,922 | 20,798 | 12,323 |
| IMEM row hit | 113 | 7,379 | 10,099 | 18,574 |

The [launch labels](../synth/dc_fm_openroad/group_chip_slacks.py)
use surviving signal names. A change in the winning launch alone
cannot establish a change in IMEM path delay. Future changes should
compare the same row-hit startpoints at both corners and retain the
fixed FIFO query.

## Verification boundary

Every run accounts for 87,180 core endpoints and 1,062 host endpoints.
The census accounts for 40 constant pins and eight Gray CDC exclusions,
with no unexplained pins. All 32 DOT sum registers are timed. Core hold
WNS stays at +42.3979/+62.6402 ps. Host setup and hold are positive,
the reports show zero slew and capacitance violations, and 63,069
reset pins per corner pass recovery and removal. The 29 tests for pin selection, tree recovery, census and group
reports passed. The remaining SS
directed setup failures include telemetry, MBIST, ICU, MXM product
and reduction.

Collapsing the positive buffer trees must recover the raw netlist
byte for byte, including the direct pin. Formality X-2025.06 checks
the remaining buffer connections from 4,812 roots. This cut leaves
whole-chip RTL-to-gate proof open. Placement, routing, extraction and
physical signoff remain outstanding. Added load on QN and wire delay
need a placed recheck.

## Reproduce

First create B, C and D using the [original replay](CHIP_DOT_LOADS.md).
Keep its environment, raw map, SDC and single-CPU selection. Continue
from the same checkout with fresh output directories.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
base="$OUT/chipD"
src="$base/trees/groq_lpu_chip_top_mapped.v"
python3 -B "$f/test_chip_fifo_bypass.py" -v
python3 -B "$f/test_chip_critical_bypass.py" -v
bash "$f/run_row_grant_sta.sh" "$src" "$base/groups" "$OUT/rdD"
mkdir "$OUT"/chip{E,F}
python3 -B "$f/chip_critical_bypass.py" "$raw" "$src" "$base/groups" "$OUT/chipE/trees" --per-root 1
python3 -B "$f/chip_fifo_bypass.py" "$raw" "$src" "$OUT/rdD" "$OUT/chipF/trees"
for d in "$OUT"/chip{E,F}; do
  eco="$d/trees/groq_lpu_chip_top_mapped.v"
  bash "$f/run_chip_group_sta.sh" "$eco" "$OR_REPLAY_SDC" "$d/groups"
  python3 -B "$f/check_chip_census.py" "$eco" "$d/groups" >"$d/census.log"
  bash "$f/run_chip_map_sta.sh" "$eco" "$d/dual"
  bash "$f/run_chip_trees_lec.sh" "$raw" "$eco" "$d/buffers"
  python3 -B "$f/check_chip_resets.py" "$d/dual" "$raw" "$d/buffers" >"$d/resets.log"
done
bash "$f/run_row_grant_sta.sh" "$OUT/chipF/trees/groq_lpu_chip_top_mapped.v" "$OUT/chipF/groups" "$OUT/rdF"
for d in "$OUT"/chip{D,E,F}; do
  python3 -B "$f/group_chip_slacks.py" "$d/trees/groq_lpu_chip_top_mapped.v" "$d/groups" >"$d/paths.json"
done
```
