# Full-chip fanout trials on predictive ASAP7

The best of six explicit buffer trials removes every observed setup failure
**from the two MXM bank registers** to the 8,192 registered INT8 products
at both corners. With all launch points enabled, 2,701 endpoints still fail
at TT and 7,824 at SS. The worst product path now starts at PC bit 101 in
both corners. This is an optional mapped-netlist experiment. The chip RTL,
144-bit issue format, arithmetic, II, two-cycle latency and physical flow
defaults are unchanged.

## Scope and controls

The fixed input is the [single-superlane FF-storage chip](SRAM_MARCH_RETENTION.md#full-chip-comparison-before-placement)
mapped by Yosys 0.53+81 from `c0a1398`. The full map SHA-256 is
`7ceac0a473379551f69d9c8d85366cf9be8ac2c0d1723a40e0135cfe88f86843`.
Every variant starts from those same bytes. All runs used native OpenROAD
v2.0-17598-ga008522d8, the same ten TT/SS RVT libraries and the same
normalized SDC. The core clock is 1,200 ps and the host clock is 2,400 ps.
The measurements include cell pin capacitance and literal ties, ideal
clocks and zero interconnect RC. There is no automatic fanout repair.

These are directed searches **before placement**. Large extrapolations on
the untouched map make absolute deltas from that map unreliable for
frequency estimates. There is no new chip WNS, clock-tree, parasitic,
power, electrical, congestion or route signoff result here. The earlier
[global route](CHIP_ASAP7_DUAL_CORNER.md) used different logic and physical
repair. Its timing cannot be subtracted from this table.

## Matched experiments

| Trial | Changed networks | Added buffers | Area with ties (µm²) | Bank SS setup (ps) | All product SS setup (ps) | MBIST SS (ps) | ICU SS (ps) |
|---|---|---:|---:|---:|---:|---:|---:|
| Input | Original map | 0 | 107521.1140 | −37199.9922 | −37199.9922 | −6126.8218 | −5981.3877 |
| R | Only core reset | 4601 | 107990.6920 | −37199.9922 | −37199.9922 | −6057.8638 | −5912.4297 |
| 1 | Both polarities of both MXM selects | 656 | 107588.0653 | −41.6353 | −2922.6353 | −6126.8218 | −5981.3877 |
| 2 | Trial 1 plus data cones at ≥64 pins | 13069 | 108854.9361 | −28.3955 | −968.0470 | −18616.1816 | −19403.4082 |
| 3 | Trial 2 plus core reset | 17670 | 109324.5142 | −28.3955 | −968.0470 | −434.2594 | −1181.6356 |
| 4 | Trial 3 with sized bank trees | 17506 | 109381.3762 | +24.0271 | −967.9837 | −434.2594 | −1181.6356 |
| 5 | Trial 4 with sized data trees at ≥32 pins | 17654 | 110514.4317 | +24.0271 | −821.0190 | −363.7689 | −1110.2394 |

The data trees cover the union of combinational paths backward from the
product D inputs and forward from `csr_mbist_en` and `effective_icu_en`.
Selection stops at sequential boundaries. Clock and asynchronous control
nets are excluded from this selection. The explicit `--core-reset` option
distributes the existing core reset driver to its 61,332 loads, including
240 combinational inputs, 60,981 RESETN pins and 111 SETN pins. No clock or reset exception was added.

Trial 2 is a rejected control. Its SS core reset root drives 43,192.35 fF.
On the MBIST path the OAI21 input A1 has a slew of 55.85 ps. The same
gate's B input connects to core reset. Its output slew of 104,547.70 ps
reaches a BUFx4 with an input-transition table ending at 320 ps. The
reported 17,392.10 ps buffer delay is extreme table extrapolation. All
61,092 recovery endpoints fail at both corners. Adding the reset tree in
trial 3 isolates that interaction while keeping the data topology fixed.
Trial R alone still leaves slow data paths.

Each [bank](MXM_CTRL_RETIME.md#weight-bank-select-loads-before-placement)
keeps the inverter input directly connected to QN. The separate QN and
positive trees serve 2,183 and 2,181 original functional pins per MXM.
Trial 3 uses 4, 23 and 137 BUFx4 cells in successive levels on each polarity.
Trials 4 and 5 use BUFx5, BUFx10 and BUFx12f, with 2, 18 and 104 cells on
QN and 3, 15 and 104 on the positive branch. This lowers the QN load and
raises drive near the sinks. The last 982 SS bank setup failures in trial
3 disappear in trial 4. This grouping follows mapped instance order.
Placement may change the preferred grouping, especially with only 24 ps
of margin. Trial 5 also uses BUFx5 internally and BUFx10 at the leaves
of the extra data trees. Its threshold and drive changes were tested
together. The combined change costs 1,133.06 µm² versus trial 4 and reduces
the TT/SS product failure counts from 4,848/8,192 to 2,701/7,824.

## Trial 5 endpoint coverage

| Search | TT worst slack (ps) | SS worst slack (ps) |
|---|---:|---:|
| Bank to product setup | +420.6506 | +24.0271 |
| Bank to product hold | +186.0972 | +270.8127 |
| Any launch to product setup | −139.6939 | −821.0190 |
| Any launch to product hold | +98.7681 | +145.0467 |
| Product launch through reduction, setup | −104.6107 | −773.9675 |
| PC 101 to APB telemetry, setup | −117.8755 | −749.3032 |
| All 32 MXM PC bits to APB telemetry, setup | −117.8755 | −752.5073 |
| Any launch to APB telemetry, setup | −117.8755 | −752.5073 |
| MBIST launch, setup | +155.6668 | −363.7689 |
| Through ICU enable, setup | −337.4743 | −1110.2394 |
| Core reset recovery | +959.5547 | +846.8027 |
| Core reset removal | +188.4214 | +281.3081 |

The four product searches each check one worst path per original D pin
per corner. All 8,192 unrestricted setup slacks increased versus the input.
All 8,192 unrestricted hold slacks decreased, but none failed. The two
asynchronous checks each cover the exact 61,092 original core reset pins
and pass. The remaining rows use directed worst-path searches. The
reduction path still requires separate work. Cell area including ties
increased 2.784% versus the fixed input.

| Worst setup launch per product | TT endpoints | TT failing | SS endpoints | SS failing |
|---|---:|---:|---:|---:|
| pc_sl[69] | 4048 | 1280 | 62 | 46 |
| pc_sl[76] | 48 | 0 | 4034 | 3794 |
| pc_sl[101] | 4096 | 1421 | 646 | 614 |
| pc_sl[108] | 0 | 0 | 3450 | 3370 |

The PC register names come from the inverter connections on the original
map. Each column partitions the worst path per endpoint. Other violating
paths can be hidden by a worse launch. These four bits are bits 5 and 12
of the two 16-bit MXM PCs. They participate in bounds checking for the
eight-row IMEM. An RTL change must preserve same-cycle out-of-range HALT,
the full PC and the fetch/write contract. The worst SS path through ICU
enable starts at the register driving `dma_busy`. Constraining that path
away would conceal a real control dependency.

## Equivalence and evidence

An independent parser accepts a whitelist of non-inverting buffer masters.
It checks each changed sink position, follows its unique parent chain,
rejects cycles, missing nodes and unused branches, removes the new logic
and requires byte-for-byte equality with the reference. Formality X-2025.06
then compares the extracted buffer network using the ASAP7 Verilog models
against direct root-to-sink connections. Every root is an independent input,
including the two polarities. Trial 5 matched 1,104 inputs and passed
230,991 compare points with zero unmatched. The proof covers the extracted
trees. Full-chip RTL-to-gates equivalence, pulse integrity and routed
reset skew remain open. The checker tests include a separate miniature
netlist, 14 rejected mutations, an incomplete reset tree, a duplicated
timing endpoint and four incorrect detail reports.

WSL Ubuntu-24.04 on HC-202609011030 ran one thread per job, pinned to
CPU 16 or 17 with at most two concurrent jobs and no GPU. Trial 5 used
7.44 s for generation, 32.92 s for structural verification and Formality,
and 180.64 s for STA with peak RSS 3,779,224 KiB. Raw reports reside in
`/home/ubuntu/groq_runs/recovery_e5565ee/bank02`. The trial directories are `baseline`, `staR1`,
`sta1`, `sta2D1`, `sta3`, `sta4` and `sta5`. A fresh generation reproduced
the netlist and manifest byte for byte. `sta5replay` matched all 36 original
report files. `qualified_base` and `qualified5` repeat the input and trial 5
with additional unrestricted hold detail and independent endpoint checks.
The intermediate trials used the earlier product summaries. The original reset-only wrapper
failed during a concurrent script edit and was rerun in `staR1`. The
first diagnostic launch for trial 2 stopped before STA due to the working
directory and was rerun in `sta2D1`. Logs are retained. The compact record
is `chip_fanout_preplacement` in the [measured data](../synth/dc_fm_openroad/ppa_measured.json).

## Reproduce

Start with the [full chip map](MXM_ZERO_TELEMETRY.md#reproducing-the-measurements),
the local ASAP7 PDK and an existing Formality setup. Set `mapped` to the
original flattened Verilog, `run` to a fresh output directory and
`OR_CPUS` to an available CPU. Verify the input digest for a matched replay.

```bash
set -euo pipefail
flow="$PWD/synth/dc_fm_openroad"
mkdir "$run"
export OR_CPUS OR_BANK_ENDPOINTS=1 OR_TREE_DIAGNOSTICS=1
python3 -B "$flow/test_chip_trees.py" -v
bash "$flow/run_chip_map_sta.sh" "$mapped" "$run/base"
python3 -B "$flow/insert_chip_trees.py" "$mapped" "$run/tree" \
  --bank-taper --core-reset --cone-limit 32 --control-taper
new="$run/tree/groq_lpu_chip_top_mapped.v"
bash "$flow/run_chip_trees_lec.sh" "$mapped" "$new" "$run/lec"
bash "$flow/run_chip_map_sta.sh" "$new" "$run/sta"
python3 -B "$flow/compare_chip_trees.py" "$run/base" "$run/sta" "$run/lec" \
  --reference "$mapped" >"$run/comparison.json"
```

For trial R use `--reset-only`. Trial 1 uses no extra flags. Trial 2 uses
`--cone-limit 64`. Add `--core-reset` for trial 3 and then `--bank-taper`
for trial 4. Compare every run to the same unmodified map. Keep these
experiments separate from a physical flow that already rebuilds reset trees.
