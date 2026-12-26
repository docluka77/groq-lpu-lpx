# KV handshake and chip timing at d28a409

The chip now has two additional core outputs. The native OpenROAD run
created a fresh SDC from the mapped chip with 1,607 core inputs, 753 core
outputs, 148 host inputs and one host output. After removing comments
the only four added commands are a 120 ps output delay and a 5 fF load
on each of `kv_in_ready_o` and `kv_pending_o`. The original 1,200 ps
core and 2,400 ps host periods and timing exceptions are unchanged.
The SDC SHA-256 is `c88c96fd2e4e3bc3c6c54fc5626657a909d905aa2d1b2d1f96fbfc711b4452d3`.

This is a one-superlane, reduced FF-storage chip in predictive ASAP7
with ideal clocks and no wire RC. The table gives directed slack
measurements before placement with OpenSTA 2.6.0. Both runs use the
same ten TT/SS Liberty inputs and new SDC. These searches do not
measure global WNS or post-route performance.

| Slack in ps | Buffered TT | Buffered SS |
|---|---:|---:|
| KV input ready max / min | +804.0165 / +225.1902 | +660.7332 / +277.2581 |
| KV pending max / min | +962.2602 / +224.4145 | +900.3651 / +275.6208 |
| Effective ICU enable setup | −141.3165 | −834.7498 |
| MBIST enable setup | +230.0598 | −258.9829 |
| APB telemetry setup | +203.3248 | −244.2629 |
| INT8 product input setup | +50.2978 | −536.6497 |
| INT8 reduction setup | −102.9704 | −782.4235 |
| Row input setup | +342.6652 | −106.5930 |
| Reset recovery / removal | +959.9679 / +187.2712 | +847.7304 / +279.0174 |

SS has **6,157 of 8,192** product inputs below zero with TNS
−1,886,970.8533 ps. SS also fails at 40 of 64 row inputs.
TT passes both sets. All reported min product and row checks pass.
Both corners cover 61,162 reset pins in each direction without a
negative reset margin. The old direct MXM PC to APB search found
no path. The row-selected telemetry path still fails at SS.

## Interpret the unbuffered result

The maximum ready path starts at the core reset synchronizer. On the
raw map `core_rst_n` directly drives the reset distribution and the
ready gate. Extreme unbuffered load gives SS slack −333,226.7188 ps
and TT slack −201,365.3281 ps. These are diagnostic estimates beyond
practical cell loading. The explicitly buffered SS path now reaches
the output at 419.2668 ps with 1,080 ps required. There is no reset
false path through this output. The other three max/min checks per
corner retain their original slack.

The worst buffered ICU enable search starts at `_1427362_` through
`dma_busy`, `effective_icu_en` and NIM stream input bit 56. It ends at
`_1229923_`, driving transmitted CRC bit 2. At SS, the stream bit
arrives at 916.6064 ps, the capture D input at 2,000.2083 ps and the
required time is 1,165.4584 ps. The structural trace reaches all 128
stream bits from ICU enable. This motivates the separate
[NIM preselection change](NIM_PRESELECT.md).

## Provenance and replay

The archive on WSL Ubuntu 24.04 host `HC-202609011030` is
`/home/ubuntu/groq_runs/recovery_e5565ee/kv01`. One logical CPU
(17) was used at a time for this map and its timing runs. No GPU was used.

- Yosys 0.53+81 in `mapD` counted 785,557 objects including 654
  `$scopeinfo` entries. The emitted netlist has 784,903 standard cells
  and 103,749.5012 µm² of mapped area. OpenROAD 2.0 in `rawD` reports
  108,778.9451 µm² after explicit ties. Neither number is die area.
- `treesDT` adds 19,609 buffers at cone threshold 20. Structural
  reversal recovers the original netlist hash. Formality X-2025.06
  verifies a cut with 1,593 inputs and 254,804 outputs in `proofDT`.
  This cut covers the inserted trees only. Full-chip RTL-to-gate
  equivalence remains open.
- The paired OpenSTA reports are `rawDS` and `dualDT`. The first
  comparison also compared the two netlist-specific SHA-256 comments
  as search commands. The revised checker validates each marker against
  its own netlist before comparing the probes. Changed commands and
  missing, duplicate or incorrect markers still fail. The accepted
  comparison is `pairedDT2.json`. The directed trace is in
  `nim01/coneD1/report.json` alongside the NIM runs.

Use the exact `d28a409` RTL and the current analysis scripts in a
configured [Linux shell](WSL_RECOVERY.md). Choose a free CPU via
`OR_CPUS`. The `map` variable points to the full Yosys mapped
`groq_lpu_chip_top_mapped.v` generated with `chip_map`. Use fresh paths.

```bash
f=synth/dc_fm_openroad
unset OR_REPLAY_SDC
export OR_TREE_DIAGNOSTICS=1 OR_BANK_ENDPOINTS=1 OR_FETCH_ROWS=1
bash "$f/run_chip_map_sta.sh" "$map" "$run/rawD"
python3 -B "$f/insert_chip_trees.py" "$map" "$run/treesDT" \
  --bank-taper --core-reset --cone-limit 20 --control-taper --row-inputs
eco="$run/treesDT/groq_lpu_chip_top_mapped.v"
bash "$f/run_chip_trees_lec.sh" "$map" "$eco" "$run/proofDT"
export OR_REPLAY_SDC="$run/rawD/map.sdc"
bash "$f/run_chip_map_sta.sh" "$map" "$run/rawDS"
bash "$f/run_chip_map_sta.sh" "$eco" "$run/dualDT"
python3 -B "$f/compare_chip_trees.py" "$run/rawDS" "$run/dualDT" \
  "$run/proofDT" --reference "$map" >"$run/pairedDT2.json"
python3 -B "$f/chip_nim_cone.py" "$eco" --sta "$run/dualDT"
```
