# DOT and memory control on one remapped chip

This experiment combines the [carry-save DOT](DOT_CSA_TIMING.md)
with explicit FIFO load selection and a [sibling buffer tap](IMEM_GRANT_TIMING.md)
on the same netlist. The new measurements use one superlane, scaled
FF storage, predictive ASAP7 RVT, ideal clocks, zero interconnect RC
and the same 1200 ps SDC before placement. The source is the optional
trial at `027f194`, applied to `d2cedc1`. The original F label in
[the production measurements](CHIP_FIFO_TIMING.md) refers to a
different mapping.

## Why a second launch search was needed

After mapping the new DOT, the global core setup table on CSA+FIFO
showed read pointer bit 0 as the worst launch on both the west and
east bank examples. No IMEM launch won those two groups. The initial
attempt to reuse the earlier IMEM selector stopped on a missing
`tt_w.rpt` before writing a candidate. Keep that run as `joint`.
Reusing the original cell IDs would select unrelated logic.

W moves inverter input `_0732802_/A` to its binary read pointer
bit-0 driver. The generator requires the same failing start and the
same first inverter in both corners. This is a separate input from
the bit-2 load moved in CSA+FIFO. Both inverted QN polarities and the
Gray crossing remain unchanged. W improved 21,067 global endpoints in
each corner with no losses. Its fixed bit-0 search improved all
21,222 reachable endpoints. That eliminated 5,568 TT and 11 SS
failures from this start, versus 212 TT and zero SS across all starts.

To recover the IMEM paths, the [fixed search](../synth/dc_fm_openroad/chip_masked_imem.py)
selects the register by its mapped label and the D pins by the
competing FIFO paths. It checks the same start and end pins on CSA+FIFO
and W. The six row-hit reports contain instruction bundle bit 281,
slice valid, KV hit, DMA memory write enable and a bank address. All
six are negative. An [export check](../synth/dc_fm_openroad/export_fixed_imem.py)
verifies their map, hashes and path details before selecting a tap.

J moves only `_0904464_/A` from `lpx_eco_n26693` to `lpx_eco_n26692`
on W. The other first-level branch is `lpx_eco_n26691`. Selection
uses no pre-remap pin IDs or assumptions about the previous NAND gate.
The new sink is an AND gate.

## What changed at the core endpoints

| 1200 ps setup | CSA+FIFO | W | J |
|---|---:|---:|---:|
| TT failing | 11,696 | 11,484 | 11,484 |
| SS failing | 33,980 | 33,980 | 33,980 |
| TT negative sum (ps) | −712,538.6766 | −681,003.5474 | −681,010.9104 |
| SS negative sum (ps) | −14,024,655.8549 | −14,014,738.5576 | −14,014,749.7947 |
| TT west from IMEM (ps) | −9.4639 | −9.4639 | +14.3533 |
| TT east from IMEM (ps) | −7.4935 | −7.4935 | +16.3237 |
| SS west from IMEM (ps) | −612.1133 | −612.1133 | −577.7339 |
| SS east from IMEM (ps) | −609.7356 | −609.7356 | −575.3562 |
| TT worst from IMEM (ps) | −64.7091 | −64.7091 | −40.8920 |
| SS worst from IMEM (ps) | −696.9422 | −696.9422 | −660.5244 |

J clears 5,877 TT and three SS failures from the fixed IMEM start.
None clear globally. The bit-2 FIFO launch still reaches 21,222
endpoints with worst slack −84.8962/−742.4844 ps. Its entire table is
unchanged by J. J improves 174 TT and 182 SS endpoints globally and
reduces slack on 60 at each corner. The total deficit grows slightly.
Prefer W over J on global metrics at this step. Using only the two
named TT results would reverse that decision.

All columns share −777.6227/−1715.8754 ps TT/SS setup WNS and
+42.3979/+62.6402 ps core hold over 87,177 timed core endpoints.
Both host groups, slew, capacitance and 63,066 reset pins per corner
pass. W and J each recover the original CSA map byte for byte and pass
579,006 buffer-cut comparisons from 4,902 inputs. The two counts
overlap. The engine simulation and direct DC proof are unchanged
from the CSA trial. No full-chip RTL-to-gate equivalence, placement or
signoff claim follows. The [measurement record](../synth/dc_fm_openroad/ppa_measured.json)
under `dot_csa_memory_control` includes all four fixed searches.

## Replay and evidence

Start with the [CSA+FIFO replay](DOT_CSA_TIMING.md#replay). Use the same
`raw`, `OUT`, SDC, PDK and flags in that checkout. Use a single available
logical CPU per run. Local results use CPU 16 for mapping, both ECOs and
the three-launch search and CPU 17 for the J fixed comparison on WSL 2
Ubuntu 24.04, HC-202609011030. Tools were Yosys 0.53+81,
OpenSTA 2.6.0 and Formality X-2025.06.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
net=groq_lpu_chip_top_mapped.v
measure_chip() {
  local d=$1 eco=$1/trees/$net
  bash "$f/run_chip_group_sta.sh" "$eco" "$OR_REPLAY_SDC" "$d/groups"
  python3 -B "$f/check_chip_census.py" "$eco" "$d/groups" >"$d/census.log"
  bash "$f/run_chip_map_sta.sh" "$eco" "$d/dual"
  bash "$f/run_chip_trees_lec.sh" "$raw" "$eco" "$d/buffers"
  python3 -B "$f/check_chip_resets.py" "$d/dual" "$raw" "$d/buffers" >"$d/resets.log"
}
mkdir "$OUT/csaW" "$OUT/csaJ"
bash "$f/run_row_grant_sta.sh" "$OUT/csaF/trees/$net" "$OUT/csaF/groups" "$OUT/rdCSAF"
python3 -B "$f/chip_fifo_winner.py" "$raw" "$OUT/csaF/trees/$net" "$OUT/rdCSAF" "$OUT/csaW/trees"
measure_chip "$OUT/csaW"
python3 -B "$f/chip_masked_imem.py" "$OUT/csaF" "$OUT/csaW" "$OUT/rdCSAF" "$OUT/masked"
python3 -B "$f/export_fixed_imem.py" "$OUT/csaW/trees/$net" "$OUT/rdCSAF" "$OUT/masked" "$OUT/rdCSAW"
python3 -B "$f/chip_imem_sibling.py" "$raw" "$OUT/csaW/trees/$net" "$OUT/rdCSAW" "$OUT/csaJ/trees"
measure_chip "$OUT/csaJ"
python3 -B "$f/chip_setup_delta.py" "$raw" "$OUT/csaW" "$OUT/csaJ"
python3 -B "$f/chip_imem_compare.py" "$OUT/csaW" "$OUT/csaJ" "$OUT/rdCSAW" "$OUT/fixedJ"
```
