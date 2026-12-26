# Eight-row fetch timing on the reduced ASAP7 chip

At 1,200 ps the [registered instruction row](ICU_REGISTERED_ROW.md) and
extended buffer trees bring the telemetry read, the 8,192 INT8 product
inputs and the 64 new row inputs above zero setup slack at TT. SS still
fails all three groups. The largest remaining deficit among the measured
groups is the path through the effective ICU enable. It got **worse** at
both corners.

These are directed checks on the full single-superlane FF-storage netlist
before placement. The predictive ASAP7 libraries use TT 0.70 V / 25 °C
and SS 0.63 V / 100 °C. The clocks are ideal with 1,200 ps core and 2,400 ps
host periods. No wire RC, clock tree, automatic timing repair, new timing
exceptions or new multi-cycle constraints were used. This experiment
does not update the [global-route results](CHIP_ASAP7_DUAL_CORNER.md).
The buffer transformations are optional. The RTL timing contract and
144-bit issue schedule are unchanged.

## Comparison

All entries are setup slack in ps. A positive value meets the specified
check in this model. Each entry reports the worst path in the named
search. The two product and telemetry searches allow every launch.

| Search | Earlier map TT | Registered TT | Extended TT | Earlier map SS | Registered SS | Extended SS |
|---|---:|---:|---:|---:|---:|---:|
| APB telemetry bits 24–29 | −117.8755 | +29.7778 | +213.4367 | −752.5073 | −534.0581 | −228.9128 |
| INT8 product inputs | −139.6939 | +10.6662 | +10.6662 | −821.0190 | −592.2555 | −592.2555 |
| New instruction row inputs | — | −378.9333 | +284.2415 | — | −1234.6526 | −166.9510 |
| Through effective ICU enable | −337.4743 | −380.6620 | −380.6620 | −1110.2394 | −1190.6893 | −1190.6893 |
| From MBIST enable | +155.6668 | +105.0101 | +105.0101 | −363.7689 | −455.0579 | −455.0578 |
| From registered products into reduction | −104.6107 | −90.6436 | −90.6436 | −773.9675 | −763.4858 | −763.4858 |

- **Earlier map** uses `c0a1398` and [fanout trial 5](CHIP_FANOUT.md).
  The old product setup violation counts were 2,701 at TT and 7,824 at SS.
- **Registered** uses the chip mapped from `d9d2b81` with the same tree
  selection and sizing policy. Remapping changes the logic
  structure, so the difference includes optimizer choices. The Yosys input
  chip had 779,135 mapped cells before adding 17,747 buffers. The raw
  no-tree results are archived under `rawA`. Extreme loading on that map
  leads to extrapolated delays outside the usable range of the library.
- **Extended** uses the very same registered map, adding the fan-in of
  all 64 row D pins to the buffer selection. The threshold stays at 32
  loads. This adds 71 roots (48 row outputs and 23 other signals), 8,320
  sink connections and 677 buffers. All 64 row setup slacks improved at
  each corner. The worst SS row slack gained 1,067.7016 ps. The remaining
  39 violating inputs have a sum of negative slacks of −2,459.6421 ps.

### What now limits timing

A backward traversal of the flattened gate graph stops at register
outputs. For both the 8,192 product inputs and the six telemetry bits,
there is no longer a combinational path from any of the 128 binary PC
registers. Rows of slices 4 and 6 reach both groups. STA independently
checks that PC launches return no paths and that the row launches reach
each requested endpoint. Disconnected searches are recorded as JSON
`null`. The full 16-bit PCs still drive bounds checking.

The extended trial has **0 TT and 6,450 SS** product setup violations.
At SS, slice 6 row 3 drives the worst paths for 4,096 bits (3,328 failures)
and slice 4 row 2 for the other 4,096 (3,122 failures). The bank-only
checks stay positive at +420.6506 and +24.0271 ps. Telemetry setup improves
by 331.3122 ps at TT and 523.5945 ps at SS relative to the earlier map.
Its row-only SS slack is −71.8677 ps. The worse, unrestricted SS launch
is `_1361683_` at the east zero counter's `west_i[1679]`, ending at
`csr_prdata_o[26]`. A delayed telemetry snapshot would change the live
APB value. Preserve the observation edge in subsequent optimizations.

The ICU search now starts at `dma_busy` (register `_1418578_`) and ends at
`_0950143_`, also the endpoint of the MBIST search. Compared with the
earlier map the SS deficits grew by 80.4499 ps and 91.2889 ps respectively.
The next control change should check DMA overlap, the exact busy release
edge, issue gating, MBIST entry and simultaneous host accesses. The
reduction also still misses setup. No chip frequency can be inferred
from these selected paths.

| Extended check | Endpoints per corner | TT worst ps | SS worst ps |
|---|---:|---:|---:|
| Product hold | 8,192 | +98.7681 | +145.0467 |
| Row hold | 64 | +54.6953 | +78.8538 |
| Core reset recovery | 61,156 | +959.5547 | +846.8027 |
| Core reset removal | 61,156 | +187.6550 | +280.0823 |

## Validation and limits

Yosys 0.53+81 mapped the earlier enabled source. A direct enabled ICU
comparison of `d9d2b81` and `5c32d78` proved all 2,546 points including the
64 masks, with sampled reset. The chip timing still belongs to the first
source. The later standalone ICU netlist differs in bytes.

The independent tree checker recovered the original netlist byte for byte.
Formality X-2025.06 matched 1,107 inputs and 231,565 sink outputs in the
registered trial, and 1,178 inputs and 239,885 outputs in the extended
trial, with zero unmatched points. These comparisons cover the extracted
buffer networks. Direct RTL-to-gates proof for the entire chip is open.
Rebuilding both buffer variants produced identical netlists and manifests.
Five tree unit tests passed. Eleven negative report controls rejected
invalid evidence, including a missing APB bit, a wrong launch register,
a bad hash and a missing slack.

WSL Ubuntu 24.04 on `HC-202609011030` had limited memory while other
design work was running. Standalone OpenSTA 2.6.0 read the archived
OpenROAD SDC, the ten RVT Liberty files and the Verilog with literal
constants. It does not insert physical tie cells or measure area. For
the earlier map all 38 TT/SS reports matched OpenROAD
v2.0-17598-ga008522d8 byte for byte, including reset and bank endpoints.
This control establishes agreement on that one map. The new trials
use the same standalone engine throughout. Each run logged 20 Liberty
warnings about timing groups from output ports. No STA errors were
accepted. Peak RSS was 2,194,452 KiB across the four dual-corner runs.
At most two jobs ran concurrently, each on one CPU (16 or 17) without
a GPU. The per-process virtual memory limit was 2,868,903,936 bytes.

## Remap after tying off disabled outputs

The full map was repeated from `5c32d78`, the RTL used by `0e4bb3b`.
The 2,546-point enabled ICU check in [the fetch report](ICU_REGISTERED_ROW.md)
provides a functional cross-check. Changing the unused-mode output can
still perturb optimization and physical estimates. The new map used
779,115 cells and 102,999.068640 µm² of cell area before buffer insertion.
The extended policy selected 1,178 roots, 239,877 sink connections and
18,423 buffers. Formality checked the cut with no unmatched points.
The local archive uses `mapB`, `rawB`, `treesBR`, `proofBR` and `dualBR`
under the same `pcrow01` run. The flow, TT/SS libraries and 1,200 ps SDC
were compared to `dualAR`. The following values use explicit buffers.

| Directed setup (ps) | New TT | New SS | SS change from extended |
|---|---:|---:|---:|
| Telemetry | +213.4367 | −228.9128 | 0.0000 |
| Product inputs | +10.5423 | −592.1281 | +0.1274 |
| Row inputs | +268.8745 | −194.4239 | −27.4729 |
| Effective ICU enable | −385.6073 | −1197.9078 | −7.2185 |
| MBIST enable | +105.0088 | −455.0588 | −0.0010 |
| Product reduction | −90.6436 | −763.4858 | 0.0000 |

The SS row violation count rose from 39 to 56. The number of failing
product inputs stayed at 6,450. The unrestricted setup paths through
the ICU enable and the product reduction still miss at both corners.
The absence of a direct binary-PC path was rechecked. The raw map
has heavily overloaded nets and its extrapolated delays are unsuitable
for frequency projections. This is the control for the subsequent
[MEM arbitration change](MEM_HOST_WRITES.md).

## Reproduce

Use the [WSL environment](WSL_RECOVERY.md) and the existing ASAP7 views.
Set `previous` and `native` to the old buffered map and its matching
OpenROAD results from fanout trial 5. Set `mapped` to the **unbuffered**
`d9d2b81` chip map produced by `run_asap7_7nm_signoff.sh <new-directory> chip_map`.
Set `run` to a fresh directory. Use the current checkout for the checks.

```bash
set -euo pipefail
flow="$PWD/synth/dc_fm_openroad"
mkdir "$run"
export OR_CPUS=${OR_CPUS:?choose an available CPU}
export OR_BANK_ENDPOINTS=1 OR_TREE_DIAGNOSTICS=1 MALLOC_ARENA_MAX=1
export OR_REPLAY_SDC="$native/map.sdc"
sta_run() {
  prlimit --as=2868903936 bash "$flow/run_chip_map_sta.sh" "$1" "$2"
}
bash "$flow/prove_icu_row_map.sh" "$run/ab1"
python3 -B "$flow/test_chip_trees.py" -v
export OR_FETCH_ROWS=0
sta_run "$previous" "$run/dualOld"
python3 -B "$flow/check_chip_sta_replay.py" "$native" "$run/dualOld"
export OR_FETCH_ROWS=1
sta_run "$mapped" "$run/rawA"
for key in A AR; do
  extra=()
  if [[ "$key" == AR ]]; then extra=(--row-inputs); fi
  taskset -c "$OR_CPUS" python3 -B "$flow/insert_chip_trees.py" "$mapped" "$run/trees$key" \
    --bank-taper --core-reset --cone-limit 32 --control-taper "${extra[@]}"
  net="$run/trees$key/groq_lpu_chip_top_mapped.v"
  bash "$flow/run_chip_trees_lec.sh" "$mapped" "$net" "$run/proof$key"
  sta_run "$net" "$run/dual$key"
  python3 -B "$flow/compare_chip_trees.py" "$run/rawA" "$run/dual$key" "$run/proof$key" \
    --reference "$mapped" >"$run/paired$key.json"
done
python3 -B "$flow/test_chip_fetch_reports.py" "$run/dualA"
```

The machine-readable results are under `icu_row_timing_preplacement`
in [ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json).
Local evidence is under `/home/ubuntu/groq_runs/recovery_e5565ee/pcrow01`.
The original control uses `../bank02/m5` and `../bank02/qualified5`.
`dualOld`, `rawA`, `dualA` and `dualAR` contain the four sets of reports.
A preliminary TT-only probe matched its six summary files but the shell
wrapper used the wrong grep mode after STA. That probe is excluded from
the dual-corner results.
