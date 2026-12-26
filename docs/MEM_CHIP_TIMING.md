# Full-chip timing after the MEM write fix

The 1,200 ps core and 2,400 ps host constraints, ten TT/SS RVT Liberty
inputs and ideal clocks are common to all columns. The chip uses one
superlane, reduced FF storage and the predictive ASAP7 libraries. These
are directed OpenSTA 2.6.0 measurements before placement with explicit
buffers and no wire RC. The [global-route baseline](CHIP_ASAP7_DUAL_CORNER.md)
is separate. No exception or latency changed in these experiments.

| Setup slack in ps | Control TT | MEM TT | Retuned TT | Control SS | MEM SS | Retuned SS |
|---|---:|---:|---:|---:|---:|---:|
| Effective ICU enable | −385.6073 | −162.5293 | −149.0466 | −1197.9078 | −863.7009 | −847.4968 |
| MBIST enable | +105.0088 | +330.1353 | +330.1353 | −455.0588 | −105.7577 | −105.7577 |
| APB telemetry | +213.4367 | +203.3215 | +203.3231 | −228.9128 | −244.2639 | −244.2626 |
| Registered INT8 product inputs | +10.5423 | −11.4085 | +28.5800 | −592.1281 | −625.1992 | −569.6512 |
| Product reduction | −90.6436 | −90.9353 | −90.9353 | −763.4858 | −741.8906 | −741.8906 |
| Instruction row inputs | +268.8745 | +235.0566 | +362.9326 | −194.4239 | −239.3760 | −63.1111 |

The [control](ICU_ROW_TIMING.md#remap-after-tying-off-disabled-outputs)
uses `5c32d78`. Both MEM columns use the same [corrected RTL](MEM_HOST_WRITES.md)
from `216f1bf` and the exact same unbuffered netlist. The Yosys 0.53+81
map grew from 779,115 to 782,907 cells. Pre-buffer area rose from
102,999.068640 to 103,402.613880 µm² (+0.392%). Mapping changes include
logic optimization choices. The added KV queue and pins belong to a
subsequent revision.

## What changed at the product registers

With the old 32-load selection threshold, 32 products missed at TT.
All 32 worst launches came from row 5 of slice 6. The worst path
included `imem_vliw_bundle_i[971]` with 22 loads, driven by OR3
`_1453676_` with 75.4334 ps cell delay. Lowering the threshold to 20
includes this net and 364 other new roots, adding 730 buffers. Leaf
width 16, branch factor 6 and tapered bank and control trees are unchanged.
Formal checks recovered the original netlist byte for byte. Formality
X-2025.06 verified the buffer connections with no unmatched points.

| Run | Roots | Sink pins | Buffers | Product failures TT / SS | SS row failures |
|---|---:|---:|---:|---:|---:|
| Control, 32 | 1,178 | 239,877 | 18,423 | 0 / 6,450 | 56 |
| MEM, 32 | 1,192 | 241,685 | 18,571 | 32 / 6,572 | 62 |
| MEM, 20 | 1,557 | 250,549 | 19,301 | 0 / 6,224 | 34 |

There are 8,192 product inputs and 64 row inputs at each corner.
The SS product sum of negative slacks improved from −2,284,964.3080
to −1,953,316.9299 ps on the same netlist. The 61,156 core reset
endpoints passed recovery and removal at both corners. No direct
binary-PC to product or telemetry path was found. The retuned SS
telemetry result still trails the control by 15.3498 ps.

The worst remaining path in the ICU search launches at the DMA busy
register `_1424793_` and ends at `_1227324_` driving
`gen_superlane[0].tx_crc_sl[2]`. The logic now includes the NIM operand
selector and the transmit arithmetic and parity network. The delay
through the shared execute enable warrants rechecking preselection
at NIM. Neither the product result at TT nor the buffer-only comparison
establishes chip-level closure.

## Reproduction

The WSL Ubuntu 24.04 archive on `HC-202609011030` is
`/home/ubuntu/groq_runs/recovery_e5565ee/arb01`. The `mapC` input
hashes and Git tree matched `216f1bf`. CPU 16 ran the map, buffer
insertion, Formality and buffered STA, one job at a time. CPU 17 ran
`rawC` for comparison. Each independent STA process had an address-space
limit of 2,868,903,936 bytes. There was no GPU work. Keep the original
751-output SDC for this revision only.

Follow the [registered-row replay](ICU_ROW_TIMING.md#reproduce) with
the following substitutions. Use `mapC` as the common reference for
both tree insertions and `rawC` for both before/after comparisons.

| Selection | Insertion arguments | Tree | Proof | Timing | Comparison |
|---|---|---|---|---|---|
| 32 | `--bank-taper --core-reset --cone-limit 32 --control-taper --row-inputs` | treesCR | proofCR | dualCR | pairedCR.json |
| 20 | `--bank-taper --core-reset --cone-limit 20 --control-taper --row-inputs` | treesCT | proofCT | dualCT | pairedCT.json |

The raw map has severely overloaded nets. Its extrapolated delays are
kept for audit only. Use `compare_chip_map_sta.py dualCR dualCT` to
isolate the threshold change. The threshold is an experiment, with
no change to the default flow or physical signoff claims.
