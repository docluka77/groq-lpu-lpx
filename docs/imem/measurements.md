# Physical implementation measurements

[English](README.md) · [中文](README.zh-CN.md) · [Layout PDF](placement.pdf) · [Figure atlas](imem-atlas.pdf) · [Pinned engineering tree](https://github.com/docluka77/groq-lpu-lpx/tree/31257a80bb4d1bd2ad085560130c272dd2a698b1) · [Pin and word traces](trace.md)

The [parent experiment](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/docs/native_imem_parent.json) places eight full-depth slots with the ICU in `groq_native_imem`. Each slot instantiates 64 predictive ASAP7 SRAMs. The [original flat run](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/docs/native_imem_grt.json) exposes all 512 arrays directly. The [slot](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/docs/native_imem_slot.json) is a separate timing boundary. The matrix engine’s additional program memory stays outside these three scopes. Parent A denotes the first run and parent B the run with extra repair. Only A and B are paired repair experiments.

The original runs used rgsver / node02. This audit re-ran OpenROAD v2.0-17598-ga008522d8 on Ubuntu 24.04 in WSL 2 with one CPU (logical CPU 13), one tool thread and one numerical thread. The runs were serialized. The original parent used CPU 21 and a 14 GiB routing limit. The local parent replays used a 14,336,000 KiB virtual address limit. The full slot rerun used 10,000,000 KiB. The results below come from the local reruns cross-checked with the archive. No new design changes were applied.

## Geometry and routing

| Scope | Size (µm) | Direct macros | Standard cells | Register cells | Guide nets | GRT wire (µm) | H / V / total overflow |
|---|---|---|---|---|---|---|---|
| Slot | 891 × 389.88 | 64 | 8705 | 4 | 11168 | 460799 | 0 / 0 / 0 |
| Flat | 1720.44 × 1452.6 | 512 | 62727 | 984 | 80962 | 7204989 | 0 / 0 / 0 |
| Parent A | 1890 × 1782 | 8 | 23645 | 952 | 24863 | 2852809 | 0 / 0 / 0 |
| Parent B | 1890 × 1782 | 8 | 36353 | 952 | 37571 | 2913867 | 0 / 0 / 0 |

The parent counts eight abstracts, each containing the same 64 SRAM layout. Direct gate and route totals exclude everything inside an abstract. Parent B has 36,353 + 8 × 8,705 = 105,993 standard cells after expansion. The 952 parent register clocks and eight block clock inputs are traced separately from the child’s 64 SRAM and four page-register clocks. The flat run exposes 512 + 984 = 1,496 clock sinks.

Each child occupies 891 × 389.88 µm. The table uses lower-left origin and axis-aligned bounding boxes. R0 translates the child. MX also reverses the y coordinate inside its bounding box. The [placement PDF](placement.pdf) uses the instance boxes and pin locations from the matched databases. Its four views show the same design at different scales. Boxes are cell extents. The two highlighted nets in the final view show global guides, including branches, clipped to that window.

| Instance | X min (µm) | Y min | X max | Y max | Orientation |
|---|---|---|---|---|---|
| `banks[0].bank` | 36.720 | 51.552 | 927.720 | 441.432 | R0 |
| `banks[1].bank` | 954.720 | 51.552 | 1845.720 | 441.432 | R0 |
| `banks[2].bank` | 36.720 | 483.552 | 927.720 | 873.432 | MX |
| `banks[3].bank` | 954.720 | 483.552 | 1845.720 | 873.432 | MX |
| `banks[4].bank` | 36.720 | 915.552 | 927.720 | 1305.432 | R0 |
| `banks[5].bank` | 954.720 | 915.552 | 1845.720 | 1305.432 | R0 |
| `banks[6].bank` | 36.720 | 1347.552 | 927.720 | 1737.432 | MX |
| `banks[7].bank` | 954.720 | 1347.552 | 1845.720 | 1737.432 | MX |

### Parent B routing resources

| Layer | Guide rectangles | Max bin count | Track resources | Track demand | Demand / resources | H / V / total overflow |
|---|---|---|---|---|---|---|
| M2 | 148195 | 2118 | 51284693 | 1478066 | 2.88208% | 0 / 0 / 0 |
| M3 | 67701 | 1213 | 61221804 | 2715749 | 4.43592% | 0 / 0 / 0 |
| M4 | 19281 | 386 | 44701536 | 591265 | 1.32270% | 0 / 0 / 0 |
| M5 | 7050 | 192 | 63104696 | 461071 | 0.73064% | 0 / 0 / 0 |
| M6 | 409 | 53 | 69280200 | 32138 | 0.04639% | 0 / 0 / 0 |
| M7 | 8 | 3 | 69279000 | 1276 | 0.00184% | 0 / 0 / 0 |

Signal layers are M2–M7, clock layers M4–M7, with a 0.25 capacity adjustment on M2–M7. The heat maps count rectangle midpoints in 90 columns × 85 rows over the parent. Color uses log(1 + count) scaled by the largest count in each layer. The 84,751 M1 rectangles remain in the guide file but are outside the six plotted layers. A mapping from rectangles to resource demand is not one-to-one. Routing overflow, violations of electrical limits and detailed DRC are separate measurements.

## Timing and electrical checks

Clock period 2,000 ps. Input and output delays 200 ps. Propagated clocks. Standard-cell corners TT 0.70 V / 25 °C and SS 0.63 V / 100 °C. The two predictive SRAM views use the same TT timing table. Slot timing abstracts are generated from each corner’s live global-route estimate. The archived flat and parent SDCs each contain one false path from `rst_n`. The standalone slot has none. No multicycle path occurs in these SDCs and the replays add no exceptions. Empty parent coverage reports do not demonstrate reset recovery or removal.

| Scope | TT setup (ps) | TT hold | SS setup | SS hold | Max slew violations | Max cap violations |
|---|---|---|---|---|---|---|
| Slot | 573.1669 | 132.4602 | 199.4973 | 201.1483 | 0 | 0 |
| Flat | -3112.2170 | -1608.7848 | -4623.5381 | -2272.3320 | 1137 | 1 |
| Parent A | -5889.5308 | -2508.1240 | -6980.2109 | -3331.4983 | 5405 | 15 |
| Parent B | -4978.9766 | -2643.6650 | -6172.3926 | -3430.4436 | 2721 | 0 |
| B minus A | +910.5542 | -135.5410 | +807.8183 | -98.9453 | -2684 | -15 |

The following counts use the flow’s `find_timing_paths` query, `-slack_max 0.0` with a 100,000 group limit. Counts refer to reported nonpositive paths. The slew and capacitance limits above come from the combined report.

| Scope | TT max | TT min | SS max | SS min |
|---|---|---|---|---|
| Slot | 0 | 0 | 0 | 0 |
| Flat | 8000 | 26008 | 8264 | 26008 |
| Parent A | 1930 | 1805 | 1975 | 1848 |
| Parent B | 1594 | 1907 | 1738 | 1911 |

The slot coverage report flagged 192 tied padding inputs. The flat coverage audit accounts for 1,536 padding pins. The parent coverage files were empty. Parent checks see block interface arcs only. All four route logs contain STA-1212 warnings. The slot run also records RSZ-0065. The original parent flow reported two failed dense-placement attempts at 10 and 17 GiB. Sparse legalization succeeded.

The two parent inputs match in Verilog, initial legal coordinates, block views and SDC semantics. B re-estimates placement RC before clock repair and runs an additional design repair after initial legalization. The repair adds 12,707 buffers to 6,777 nets, resizes 12,695 cells and takes the 23,038-cell design to 35,745 cells before CTS. The final counts also reflect clock synthesis. A decrease in slew violations does not imply that hold improved. See [the worst paths](trace.md#paths).

<a name="power"></a>
## Power estimates in mW

These are vectorless OpenROAD estimates from the same process that routed each design. The archived flow reports TT. The new runs reproduce the archived TT tables and add SS with the identical activity settings. Values in watts were multiplied by 1,000. Internal, switching and leakage are components. Sequential, combinational, clock and macro are a second partition of the same total. Small differences in sums come from report rounding.

| Scope | Corner | Internal | Switching | Leakage | Total |
|---|---|---|---|---|---|
| Slot | TT | 90.2087 | 2.50721 | 8.25107 | 100.967 |
| Slot | SS | 89.9795 | 2.08604 | 8.27337 | 100.339 |
| Flat | TT | 725.088 | 32.286 | 65.9973 | 823.371 |
| Flat | SS | 722.5 | 26.9534 | 66.2029 | 815.656 |
| Parent A | TT | 7.41787 | 10.6145 | 0.00959853 | 18.0419 |
| Parent A | SS | 5.85236 | 8.53255 | 0.133151 | 14.5181 |
| Parent B | TT | 9.08253 | 11.2109 | 0.0129032 | 20.3063 |
| Parent B | SS | 7.13783 | 8.99284 | 0.178808 | 16.3095 |

| Scope | Corner | Sequential | Combinational | Clock | Macro | Total |
|---|---|---|---|---|---|---|
| Slot | TT | 0.00356359 | 2.46377 | 0.744612 | 97.7555 | 100.967 |
| Slot | SS | 0.00280013 | 1.98426 | 0.596973 | 97.7535 | 100.339 |
| Flat | TT | 0.572692 | 30.5601 | 7.92815 | 784.358 | 823.371 |
| Flat | SS | 0.453011 | 24.6677 | 6.34765 | 784.335 | 815.656 |
| Parent A | TT | 0.528514 | 14.6789 | 2.83452 | 0 | 18.0419 |
| Parent A | SS | 0.417328 | 11.8504 | 2.25036 | 0 | 14.5181 |
| Parent B | TT | 0.510108 | 16.8335 | 2.96273 | 0 | 20.3063 |
| Parent B | SS | 0.402627 | 13.5581 | 2.34873 | 0 | 16.3095 |

Parent timing views report no internal macro power. Comparisons between flat and parent totals therefore have no energy interpretation. The standalone slot is dominated by modeled SRAM power. It is unsafe to infer an integrated total or energy per token from these reports. Neither the gate-level stimuli nor model-level activity were used for power.

## Reproduction and safeguards

Use the [pinned physical flow](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/synth/dc_fm_openroad/run_native_imem_parent.sh) with the project environment, a fresh output directory, the exact mapped IMEM input, matching libraries and a licensed VCS setup. The original launcher uses containers. [Slot flow](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/synth/dc_fm_openroad/run_native_imem_slot.sh) · [Parent legalization and route](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/synth/dc_fm_openroad/native_sparse_imem.tcl) · [Metrics and abstract export](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/synth/dc_fm_openroad/openroad_pr.tcl) · [Replay](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/synth/dc_fm_openroad/replay_native_imem.sh)

```bash
bash synth/dc_fm_openroad/run_native_imem_parent.sh "$imem_dir" "$RUN/imem_parent"
```

The launcher reconstructs the repaired parent. Exact historical comparisons also require the archived checkpoints. For this audit the parent and flat runs start from the corresponding post-CTS ODB and SDC. Reapply the flow RC settings and propagated clocks, run `global_route` with 40 congestion iterations, then estimate parasitics from that routing solution. Generate both power reports and expanded timing paths in that same process. A saved ODB plus guides alone cannot recover the live estimated RC.

An exploratory restart from slot post-CTS gave SS setup +200.0755 ps and a different guide. That result was discarded. The reported slot starts from the mapped input and repeats the full placement, timing repair and routing flow. An initial coordinate export lacked the die-area variable. A fresh clean run explicitly queried the block and die area and regenerated every compared output. The resulting slot LEF and both timing Liberty files are byte-identical to those used by the parent.

The following reporting commands supplement the flow after global-route parasitics are active. They do not modify the design or timing constraints.

```tcl
set_power_activity -global -activity 0.15 -duty 0.5
foreach c {tt ss} {
    report_power -corner $c -digits 5
    foreach k {min max} {
        report_checks -corner $c -path_delay $k -digits 4 -format full_clock_expanded -fields {net fanout slew cap input_pin}
    }
}
```

The VCS X-2025.06-SP1 rerun uses the archived composed netlist and the [unmodified testbench](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/uvm_tb/vcs/native_sram/tb_gate_imem.sv) with a passive observer. It reports 11 TFIPC warnings and a WSL kernel support warning. A separate reader regenerated test words independently. The readout, negative control and all 32,926 samples are described in the [gate record](trace.md#crossing).

This is a predictive global-routing study. It provides no detailed routing, extracted sign-off parasitics, production DRC, closed parent timing, SDF timing validation or full-chip equivalence claim. The [post-DMA RTL checks](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/docs/native_dma_replay.json) and the [older 1,200 ps SoC study](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/docs/DOT_DMA_INTEGRATION.md) remain separate.

## SHA-256 receipts

The first four artifacts per scope match the archived bytes. The archived timing summaries for four corner/check pairs per scope also match the local outputs. The remaining names identify local supplementary observations. Hashes identify the exact files without publishing design databases, netlists, logs or PDK files.

### Slot files

| Artifact | SHA-256 |
|---|---|
| `global.odb` | `dc82062d3a32b1e4116e3bfe146a93cec0b281fdc70b33d67b51efcc60bca250` |
| `route.guide` | `256d6f060f20704812909880cf3dd85820910c9d0f649772d8e99a24aafcf5db` |
| `routed_netlist.v` | `d0c773b045e059ab13b30630d1c24f40c583bbf96ca5539b11ca41de92ffe898` |
| `limits.rpt` | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` |
| `cells.tsv` | `483699401ddd90cfe093925bf889c09cca507d6d6c37e092ccc0845eb6a4a782` |
| `pins.tsv` | `31b21c2951d5a42d41ffaddd7f451a52959c2bcb5fc5f5c0fa2d4f03e37167f5` |
| `ss-max-full.rpt` | `2104d7380ffba7444c4220165424284de901b3bf66a58e3aba5c4d45a94fec22` |
| `ss-min-full.rpt` | `01cff534fef003ac27950901e079695b4100e3cf75c008974647dc2e980c9941` |
| `local.log` | `13c00fa29aa731fe9a3abdfefeaf78e4d6670006b988526138a273b2ef93e459` |

### Flat files

| Artifact | SHA-256 |
|---|---|
| `global.odb` | `320a6ecb217f908928f06d5b8aa53d9561b572aa3ae9b512d0f6fe7c0fa1afb6` |
| `route.guide` | `40fe5e97c14371a46870648afc9d4726e61558404895d6bb40877529d2a718ab` |
| `routed_netlist.v` | `70807bd48cebabb2597924001a4f20ae662014274f90b7dd0d9130674c1e7eae` |
| `limits.rpt` | `1eead69e08f81a46b402a7b16ca6fa0607b02cb1fb63da7e39d8c8aafc578840` |
| `cells.tsv` | `1c0e6948783d690d7409460412a9b400e35cbe24c7fc7dcbce94b389c1502e33` |
| `pins.tsv` | `504c691575fea592df12d48be548ef521c69996dd4602dac3304859081bfde1b` |
| `ss-max-full.rpt` | `f8cea806af7be084bcb92cf90f875ea62142e092a487a13bc0db27daa725ab04` |
| `ss-min-full.rpt` | `1a79aca5f852be5417a30d4bf7cd602298eaaa91c39c77e88973a1b89cddfdc1` |
| `local.log` | `226e81098c450c739ca8dabb8639dba9099f07292b8e22fc1b7822396cadd26d` |

### Parent A files

| Artifact | SHA-256 |
|---|---|
| `global.odb` | `9dc7d1a4cba9676c5fb1f41e1840447642794fc226c3db131e3a16f3762c682a` |
| `route.guide` | `24e7a794da064e20805eea4e6d41ba5c2e5527e3f92f289ff8149e1e3ff1d74f` |
| `routed_netlist.v` | `ead7d9f8b9b579e07730712e9fd71930e21bf3cbc194c7efbcf1c5cac6879460` |
| `limits.rpt` | `e7c15d454a9cdedfadcf435d3a79b95c0ed29b753e44ec95588a9e0b06fe6d84` |
| `cells.tsv` | `e40e892808ecf307bed70d70b0085848bc6949f9bc556e3025d09c23325a5512` |
| `pins.tsv` | `355c4f3c61bf28b215a3048c2628e24b7b4952c5b6a3f62117895c2fb5365e12` |
| `ss-max-full.rpt` | `557b731993c45ac36097c9c4d52f55b750e125417fd6436497176208f4c1aac5` |
| `ss-min-full.rpt` | `7c9d635e353c2df05666c1108f818e6aef6877f9ce797fab651c2d9e83a82d64` |
| `local.log` | `f21b71c7bbc015e07858c699defdf93d18fb55cc7af9f3fe514f2a02e6e3e0ed` |

### Parent B files

| Artifact | SHA-256 |
|---|---|
| `global.odb` | `6484c9c672a63c9fb35a884455a4fabaf3ab7960927eec6dd87e427a9bf720ce` |
| `route.guide` | `207e253035bae74999e7c75f84329dd4759dce1f2b39035b8b89364153bd796f` |
| `routed_netlist.v` | `1117c4cbc3aa4aaf468a08b3381de3cb75769a4a7f66708342938cbaeb5a9274` |
| `limits.rpt` | `9dfc88bfe8712eb6bc0aa04218ef638f03b90f92fbb912299f104de018504d67` |
| `cells.tsv` | `f8fc612d9ae0de6da0422f29d9942d9394e819fc07ebf8e821d5251817ff796d` |
| `pins.tsv` | `22664ee247747430d0ae17179b52026fe279b0c3b990e366f915cd099c58fdff` |
| `ss-max-full.rpt` | `ca77c59a0c47cc1315cf83d76d9f1b88fa912ed605ef16c7233cff74c2d89d99` |
| `ss-min-full.rpt` | `23560d019b7120d4be8782b032798d072a002c994b889cfa914f7c37ad2d9d46` |
| `local.log` | `509e90f40d71b62dadcd13159cadc1153f194425212c0a39db8200ceabc39a1b` |

### Common inputs and gate checks

| Artifact | SHA-256 |
|---|---|
| `parent.v` | `2c3b955c6ad3c17296c4bcad30940dde7518c3350ebf22bfb76fad73283b01c5` |
| `slot.lef` | `8e25fdd48bb2ad2d7df28331245cf6c94b0df7cb9f1b7f4c9b38d60db58f6b91` |
| `slot_tt.lib` | `a1d05f8a4d0726437486a4a3f748b6765803d584698a9ea7d185384b2c9e3626` |
| `slot_ss.lib` | `2e63e095c86cde27a943661c5ee9fdbe10b5a525091950ff1b9a2b028fa150be` |
| `composed.v` | `366ae34a08a943456b96370656bc3d8ac57fc7bac7274624f5135d428a5f31d5` |
| Initial legal coordinates | `9ed3f1c1aa16b6be7b71148e96b9e9cada98669096162ed7d16bae94f304b898` |
| IMEM mapped input | `db16698ec1650ee565c70050e8b59eca524454dcda0b97221744bc68271726ab` |
| `compile.log` | `72ee0d72034e4ee13ee90a720d01ed46de81e9ca26d373962feaf3b94dd9efd4` |
| `normal/readback.txt` | `75b2d2a30f347f4fed493be2f5ea29014c16c5a6cc24dd3b855d55091b84a593` |
| `normal/sim.log` | `2a0bb106d3b70c5c3b318ab785e44be2562950c6b2fa0e7257014b6dd91cad84` |
| `flip/sim.log` | `71ab9a45c3c21d11b5871f2c5f4726583d3025c0987b132bd5067548b99f7bea` |

[Pin and word traces](trace.md) · [Physical guide](README.md) · [中文图解](README.zh-CN.md)
