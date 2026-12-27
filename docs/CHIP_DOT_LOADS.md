# Critical DOT loads on the 1200 ps chip map

Two rounds of [critical pin selection](../synth/dc_fm_openroad/chip_critical_bypass.py)
improved the worst setup margin by 20.0082 ps TT and 41.2752 ps SS.
**Setup remains open at both corners.** The same 11,822 TT and 33,938 SS
core endpoints fail throughout. This is a candidate buffer topology for
placement. The production RTL and 144-bit schedule are unchanged.

The [FIFO follow-up](CHIP_FIFO_TIMING.md) uses D as the common
base of two separate experiments. One restores a single inverter
input driven by the FIFO pointer and clears 661 TT setup failures.

## What was measured

A fresh Yosys 0.53+81 / slang / ABC map of `4ab2e8c` on HC-202609011030
used the full LPX chip top with one superlane, four banks, three address
bits, eight IMEM entries, CDC, pipelined VXM and speculative sampling.
Storage uses flip-flops. MXM FP8 and FP16 are disabled. All runs used
CPU 16 alone on WSL Ubuntu 24.04 with a VCS job on CPU 17. The first
launcher stopped before synthesis because the local STA wrapper lacked
its installation paths. The rerun used the existing OpenSTA 2.6.0.
The raw and buffered baseline maps are byte-identical to the earlier
[local-grant map](DMA_LOCAL_GRANTS.md).

All three searches use ideal clocks and zero interconnect RC on predictive
ASAP7 RVT TT and SS. The same SDC has SHA-256
`c88c96fd2e4e3bc3c6c54fc5626657a909d905aa2d1b2d1f96fbfc711b4452d3`.
There is no new timing exception. The raw map has 785,366 cells at
103,748.49522 µm². Each variant adds the same 45,544 buffers. No placement,
routing, extracted parasitics, power or manufacturing signoff is claimed.

| Core setup | B, fresh baseline | C, five direct pins | D, nine direct pins |
|---|---:|---:|---:|
| TT WNS (ps) | −963.3474 | −960.3438 | −943.3392 |
| SS WNS (ps) | −2066.3027 | −2057.5310 | −2025.0275 |
| TT negative endpoint sum (ps) | −910203.5971 | −910189.1996 | −909934.2268 |
| SS negative endpoint sum (ps) | −14892403.5949 | −14891155.9096 | −14890717.5703 |
| Buffered sink pins proved by Formality | 584451 | 584446 | 584442 |

For each step, read the previous worst setup paths and restore at most
one combinational input per driver to its original data net. Prefer pins
on both paths. Preserve the MXM bank selects, reset trees and a live load
on every leaf. The baseline path starts at `csr_dot_mode[2]`. In D the
TT launch moves to `dot_act_stream_i[40]` and SS still starts at that mode
bit. Both end at the register driven by `tree_sum_comb[28]`. Loading the
driver directly can slow sibling paths. Relative to B, D improved 38 TT
and 49 SS core setup endpoints and worsened 16 TT and seven SS endpoints.
The largest individual losses were 5.9753 and 7.9156 ps. No endpoint
crossed zero in either direction. The next work needs to address the
arithmetic depth and the much wider population of memory paths.

## Coverage and limits

* The census accounts for 87,536 DFF inputs and 754 outputs. There are
  87,180 core and 1,062 host timed endpoints, 40 constants, eight Gray
  CDC exclusions and zero unexplained pins. The 32 DOT sum bits are timed.
* Core hold WNS stayed +42.3979/+62.6402 ps TT/SS. Host setup and hold
  stayed +1922.5621/+46.6328 ps TT and +1758.4227/+67.2266 ps SS.
  No slew or capacitance violation was reported at either corner.
* Recovery/removal cover 63,069 synchronous-release reset pins per corner.
  The minimum margins are +958.8325/+133.3149 ps TT and
  +845.9998/+201.4131 ps SS. All four reset groups pass.
* SS directed searches stayed at −225.7277 ps for telemetry, −129.8349 ps
  for MBIST, −716.0719 ps for ICU, −529.9619 ps for product and −712.1117 ps
  for reduction. Improving the DOT path leaves all five issues open.
* The structural check collapses only positive unity buffers and requires
  exact recovery of the raw Verilog bytes. This also checks the nine
  restored direct connections. Formality X-2025.06 checks the remaining
  buffered sinks from 4,812 roots in each run. These are three overlapping
  connectivity checks. Full-chip RTL-to-gate equivalence remains open.

## Replay

Use a configured environment with one available logical CPU in `OR_CPUS`,
an absolute `ASAP7_PDK`, the original `OR_REPLAY_SDC` and a fresh absolute
`OUT`. The local records under `full48_4ab2e8c` use `chipB`, `chipC` and
`chipD`. The `chip_critical_bypass` entry in
[ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json) contains
netlist and report digests, per-corner counts and the selected pins.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
: "${OUT:?fresh directory}" "${ASAP7_PDK:?PDK}" "${OR_CPUS:?one CPU}" "${OR_REPLAY_SDC:?original SDC}"
export ASAP7_PDK OR_CPUS OR_REPLAY_SDC OR_FETCH_ROWS=1 OR_TREE_DIAGNOSTICS=1
export OR_BANK_ENDPOINTS=1 OR_ALL_SYNC_RESETS=1 OR_THREADS=1
python3 -B "$f/test_chip_critical_bypass.py" -v
mkdir "$OUT"
mkdir "$OUT"/chip{B,C,D}
bash "$f/run_asap7_7nm_signoff.sh" "$OUT/chipB/map" chip_map
raw="$OUT/chipB/map/chip_top_v2_lpx_7nm/groq_lpu_chip_top_mapped.v"
python3 -B "$f/insert_chip_trees.py" "$raw" "$OUT/chipB/trees" \
  --bank-taper --core-reset --cone-limit 18 --control-taper --row-inputs --all-data
for d in "$OUT"/chip{B,C,D}; do
  if [[ $d != "$OUT/chipB" ]]; then
    python3 -B "$f/chip_critical_bypass.py" "$raw" "$eco" "$prev/groups" "$d/trees" --per-root 1
  fi
  eco="$d/trees/groq_lpu_chip_top_mapped.v"
  bash "$f/run_chip_group_sta.sh" "$eco" "$OR_REPLAY_SDC" "$d/groups"
  python3 -B "$f/check_chip_census.py" "$eco" "$d/groups" >"$d/census.log"
  bash "$f/run_chip_map_sta.sh" "$eco" "$d/dual"
  bash "$f/run_chip_trees_lec.sh" "$raw" "$eco" "$d/buffers"
  python3 -B "$f/check_chip_resets.py" "$d/dual" "$raw" "$d/buffers" >"$d/resets.log"
  prev=$d
done
```
