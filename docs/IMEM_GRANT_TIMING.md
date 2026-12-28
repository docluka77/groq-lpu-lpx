# IMEM row hit to DMA write timing

On the [F chip map](CHIP_FIFO_TIMING.md), moving one NAND input to
the other first-level buffer on the same decode net removed **1,353 TT
and 18 SS** core setup failures without creating new ones. Use the
sibling tap for subsequent physical trials on this map. It leaves
9,808 TT and 33,920 SS failing endpoints. The worst setup path in each
corner still ends in the low-precision DOT sum bank.

## What the change does

The [selector](../synth/dc_fm_openroad/chip_imem_grant.py) checks six
directed reports from F. Each must be a failing IMEM row launch through
the instruction bundle, slice valid, KV hit, DMA write enable and a bank
address. It intersects buffered pins strictly between the bundle and KV.
Two pins survive. One is the input to the common instruction decode
NAND. The second is a load on slice valid. No PC bit, buffer count, CDC
logic, KV priority, DMA state, RTL register, latency or compiler rule
changes. Cell numbers below apply only to this map.

* **Direct pair** returns `_0911704_/A` and `_1421337_/A` to their
  unbuffered drivers. The worst individual SS loss is 10.7518 ps.
* **Valid only** changes the second pin alone. No core endpoint gains.
* **Parent** moves just the NAND input from `lpx_eco_n27157` to its
  parent `lpx_eco_n27155`. It no longer adds load to `_0180973_`.
* **Sibling** moves that input from the same leaf to `lpx_eco_n27156`.
  The two branches share the root, use BUFx5 and each drive five BUFx10
  buffers. The PC branch keeps its original first-level load. The
  [generator](../synth/dc_fm_openroad/chip_imem_sibling.py) rejects
  missing or ambiguous siblings and unequal child buffer types.

## All core endpoints

Each column is an independent change from F. The endpoint set contains
87,180 core D pins and output ports. The negative sum uses each endpoint's
worst launch. A positive margin smaller than 1 ps is still counted as
passing at the reported precision.

| Metric | F | Direct pair | Valid only | Parent | Sibling |
|---|---:|---:|---:|---:|---:|
| TT failures | 11,161 | 9,808 | 11,165 | 9,808 | 9,808 |
| SS failures | 33,938 | 33,936 | 33,939 | 33,923 | 33,920 |
| TT negative sum (ps) | −541,692.4848 | −469,189.7525 | −557,135.4807 | −469,242.3553 | −469,245.3714 |
| SS negative sum (ps) | −13,652,729.4253 | −13,519,626.3673 | −13,681,116.7115 | −13,529,069.2377 | −13,529,056.9368 |
| TT fixed / new | — | 1,353 / 0 | 0 / 4 | 1,353 / 0 | 1,353 / 0 |
| SS fixed / new | — | 4 / 2 | 0 / 1 | 16 / 1 | 18 / 0 |
| Buffered sinks checked | 584,441 | 584,439 | 584,440 | 584,441 | 584,441 |

The direct pair has the smallest aggregate deficit, but takes
`pc_sl[82]` and `bar_cnt_unused[7]` from +0.2891/+6.4998 ps SS to
−9.1801/−2.9695 ps. The parent tap still leaves PC at −0.7185 ps.
The sibling tap gives +1.5721/+7.7828 ps. It improves 9,837 TT and
9,724 SS endpoints. At each corner 18 lose margin, up to 1.5081 ps TT
and 2.2847 ps SS. Of those, two TT and three SS endpoints already
failed. The [measurement file](../synth/dc_fm_openroad/ppa_measured.json)
lists all losses under `chip_imem_grant`, together with map and report
hashes, clock groups and reset coverage.

All candidates use the predictive ASAP7 RVT reduced one-superlane
top with FF storage, 45,544 inserted buffers, ideal clocks and zero
wire RC. OpenSTA 2.6.0 used the original 1200 ps SDC. TT/SS setup
WNS is −943.3392/−2025.0275 ps and core hold is +42.3979/+62.6402 ps.
Both host groups pass. Slew and capacitance violations are zero.
Recovery and removal pass on 63,069 pins per corner. Each variant
collapses byte-for-byte to the raw B map. Formality X-2025.06 checks
the corresponding buffer cuts with 4,812 inputs. These are overlapping
checks of connectivity. Whole-chip RTL-to-gate equivalence, extracted
timing and signoff remain open. No new RTL simulation result is claimed
for a rewiring of this frozen map.

## Directed searches

A new search from `gen_fetch[1].row_hit[2]` fixes the launch at
`_0915131_/QN` for 12,935 endpoints per corner. It also searches all
21,222 endpoints from `_0740210_/QN` (FIFO binary read pointer bit 2)
and checks six fixed source-to-D pairs. The unnamed example has a
bank-address net on its path, but the register resolver has no capture
label. These searches expose paths that may lose to another launch.

| Slack or count | F | Direct pair | Sibling |
|---|---:|---:|---:|
| TT west (ps) | −22.8847 | +22.4565 | +1.7083 |
| TT east (ps) | −17.4430 | +27.8981 | +7.1499 |
| TT unnamed (ps) | −46.3886 | −1.0473 | −21.7955 |
| SS west (ps) | −639.3943 | −571.3271 | −602.6276 |
| SS east (ps) | −629.5855 | −561.5184 | −592.8189 |
| SS unnamed (ps) | −671.1393 | −603.0721 | −634.3727 |
| TT worst from this row (ps) | −82.7309 | −44.3672 | −59.1636 |
| SS worst from this row (ps) | −723.7327 | −667.6995 | −689.5999 |
| TT failing from this row | 10,052 | 802 | 5,788 |
| SS failing from this row | 12,429 | 12,426 | 12,411 |

All six before/after sibling paths still traverse slice valid, KV hit,
DMA write enable and bank address. The sibling tap removes 4,264 TT
failures when the launch is fixed, versus 1,353 across all launches.
Other sources still violate on some of those endpoints. Every FIFO
bit-2 slack is unchanged for the sibling tap at four decimal places.
The TT west margin of 1.7083 ps warrants a routed check.

## Replay

Run the [F replay](CHIP_FIFO_TIMING.md#reproduce) first. Keep the same
PDK, SDC and environment. The WSL 2 Ubuntu 24.04 records on
HC-202609011030 used CPU 17 for the candidate runs, CPU 16 for the
direct-pair query and initially 16 for the sibling query. The latter moved
to 17 after 28 seconds when a separate FM run was also using CPU 16. Each tool ran on one
logical CPU with at most two flows in parallel, no GPU. Archived inputs
are in `full48_4ab2e8c` and results in `close_faffb61`.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
raw="$OUT/chipB/map/chip_top_v2_lpx_7nm/groq_lpu_chip_top_mapped.v"
src="$OUT/chipF/trees/groq_lpu_chip_top_mapped.v"
export OR_THREADS=1 OR_FETCH_ROWS=1 OR_TREE_DIAGNOSTICS=1
export OR_BANK_ENDPOINTS=1 OR_ALL_SYNC_RESETS=1
for kind in grant valid tap sibling; do
  d="$OUT/imem_$kind"
  mkdir "$d"
  python3 -B "$f/chip_imem_${kind}.py" "$raw" "$src" "$OUT/rdF" "$d/trees"
  eco="$d/trees/groq_lpu_chip_top_mapped.v"
  bash "$f/run_chip_group_sta.sh" "$eco" "$OR_REPLAY_SDC" "$d/groups"
  python3 -B "$f/check_chip_census.py" "$eco" "$d/groups" >"$d/census.log"
  bash "$f/run_chip_map_sta.sh" "$eco" "$d/dual"
  bash "$f/run_chip_trees_lec.sh" "$raw" "$eco" "$d/buffers"
  python3 -B "$f/check_chip_resets.py" "$d/dual" "$raw" "$d/buffers" >"$d/resets.log"
  python3 -B "$f/chip_setup_delta.py" "$raw" "$OUT/chipF" "$d" >"$d/delta.json"
done
for kind in grant sibling; do
  python3 -B "$f/chip_imem_compare.py" "$OUT/chipF" "$OUT/imem_$kind" \
    "$OUT/rdF" "$OUT/fixed_$kind"
done
```
