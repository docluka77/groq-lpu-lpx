# A physical walk through eight instruction slots and the ICU

[简体中文](README.zh-CN.md) · [Home](../../README.md) · [18-page atlas](imem-atlas.pdf) · [Four placement views](placement.pdf) · [Editable diagrams](architecture.drawio) · [Measurements](measurements.md) · [Trace](trace.md)

<a name="layout"></a>
## 1. Read the physical hierarchy

[![Eight 144-bit slots surround the ICU logic](01-parent.svg)](01-parent.svg)

[Native instruction memory](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/rtl/groq_native_imem.sv) delivers eight 144-bit words per row. These eight physical slots serve a single instruction control unit (ICU). The eight compute chips in the [decoder experiment](../model/README.md) have a different role. This layout covers `groq_native_imem`. It excludes the matrix program’s 32 additional memory macros and the rest of the compute cluster.

Page 1 of the [placement PDF](placement.pdf) shows the parent beside an expansion of all eight instances. Each instance reuses the same child database with the recorded orientation. The parent has 36,353 standard cells and each slot has 8,705. The expanded drawing contains 105,993 standard cells and 512 SRAMs. Pages 3 and 4 zoom into the channel between slots 1 and 3 down to the worst hold endpoint.

<a name="organization"></a>
## 2. Store one word across four columns

[![One word spans four 39-bit SRAM columns](02-address.svg)](02-address.svg)

For host address `0x04006`, the low three bits select slot 6. The other 15 bits select row 2,048, which is page 1, local row 0. A write to slot 0 clears the other seven slots of the same row, so the compiler only has to supply subsequent nonzero words. On a read, the ICU controls the individual PCs and the [single-port memory](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/rtl/groq_banked_sram.sv) registers its page selection.

[![Sixteen pages form two physical rows](03-array.svg)](03-array.svg)

The page numbers come from the physical instance names. Each width group occupies eight columns and two rows. A macro measures 20.33 × 166.60 µm. Four columns provide 156 bits. The unused 12 input bits of the last column are tied low. That gives 192 padding pins per slot, or 1,536 across all slots. The raw arrays hold 4.875 MiB for 4.50 MiB of payload.

[![The page register limits single-slot setup](04-leaf.svg)](04-leaf.svg)

The slowest slot setup path at SS runs from page-select register `_6440_/QN` to `data_o[16]`. Arrival is 1,600.5027 ps and reported slack is +199.4973 ps. The guide overlay includes branches, with enlarged widths for readability. The [coverage audit](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/docs/native_imem_slot.json) accounts for all 192 unconstrained inputs as padding.

<a name="partition"></a>
## 3. Flat and hierarchical placement

[![Flat and hierarchical maps expose different nets](05-partition.svg)](05-partition.svg)

The flat design places 512 SRAMs directly. The parent places eight abstracts instead. Each side has its own scale. Colors in the flat view identify slot pairs. The parent counts interconnect outside the blocks only. Subtracting its wirelength from the flat total would mix two different populations of nets.

[![Where the routing guides concentrate](06-guides.svg)](06-guides.svg)

Each panel bins rectangle centers from parent B’s `route.guide` into a 90 × 85 grid. Each layer has its own logarithmic color scale. Track use comes separately from total demand divided by total resources. M3 has the highest average use. Zero global overflow leaves via, spacing and connectivity checks for detailed routing.

<a name="clocks"></a>
## 4. Two branches of the same clock

[![The same root feeds two very different arrivals](07-clocks.svg)](07-clocks.svg)

The orange branch reaches the launch clock of slot 1 on the worst setup path. The purple branch reaches the capture clock of ICU register `_12946_` on the worst hold path. One path ends at an output and the other starts at an input. The two arrivals therefore describe different timing checks. See [pin names, arrivals and coordinates](trace.md#paths).

<a name="repair"></a>
## 5. Compare two runs from the same start

[![The extra repair changes the parent network](08-repair.svg)](08-repair.svg)

Both parent runs use identical input gates, block views, initial legal coordinates and effective constraints. Parent B re-estimates placement RC before clock repair and adds a design repair after the first legalization. It resizes 12,695 cells and inserts 12,707 buffers on 6,777 nets. After re-legalization and CTS, parent B uses 61,058 µm more global wire. Neither parent runs setup or hold repair after CTS.

[![A passing slot still leaves the parent short of 2 ns](09-slack.svg)](09-slack.svg)

The colored cells show the sign and magnitude of slack. TT and SS use separate standard-cell libraries. Both use the predictive SRAM’s TT timing table. The smallest positive slot margin is +132.4602 ps for TT hold. In the parent, both setup checks improve and both hold checks deteriorate. All four slacks remain negative. The flat version also misses timing.

<a name="setup"></a>
## 6. From an opcode bit to fault_o

[![Slot 1 opcode bit 138 reaches the fault output late](10-setup.svg)](10-setup.svg)

Bit 138 belongs to the opcode at `[139:136]`. At SS the clock reaches slot 1 after 2,277.5132 ps. The abstract clock-to-output arc adds 1,453.6486 ps. The bit appears at 3,731.1616 ps, already beyond the approximately 1,800 ps output requirement. Buffers, ICU logic and the output network add more delay. Point 2, `wire21340/A`, has a reported transition time of 1,009.2159 ps. The [pin ledger](trace.md#paths) separates individual increments.

<a name="hold"></a>
## 7. Why hold deteriorates

[![Enable reaches the ICU before its hold window closes](11-hold.svg)](11-hold.svg)

In parent B, data from `enable_i` reaches `icu/_12946_/D` at 951.2612 ps. Its clock arrives at 4,359.9048 ps. The library hold check brings the required time to about 4,381.7046 ps. Relative to A, the data advances by about 146 ps while the required time advances by only 47 ps. The deficit therefore grows. Page 4 of the [placement PDF](placement.pdf) marks the register and two incoming data nets.

[![Slew violations persist even at zero overflow](12-electrical.svg)](12-electrical.svg)

The locations come from pins in the transition report. The worst reported slew falls from 2,185.73 ps to 1,085.57 ps. Capacitance violations fall from 15 to zero. Several pins can occupy one pixel. Counts come directly from the reports.

<a name="power"></a>
## 8. Power cost of the additional buffers

[![Repair trades higher parent power for setup margin](13-power.svg)](13-power.svg)

OpenROAD uses global activity 0.15 and duty 0.5. The TT estimate rises by 2.2644 mW and SS by 1.7914 mW. Internal power makes the largest contribution to both increases. The gate replay waveforms are independent of these vectorless estimates.

[![What the macro power column actually covers](14-scope.svg)](14-scope.svg)

The slot and the original flat run include SRAM power. The parent uses a slot LEF and timing Liberty models whose macro power entry is zero. The table cannot establish an integrated energy saving. Summing eight isolated slot estimates and the parent would also mix runs and activity assumptions at block boundaries. [Power tables](measurements.md#power) include component and cell-group breakdowns.

<a name="gate"></a>
## 9. Keep the failed replays in view

[![Which combinations pass the full memory sweep?](15-gates.svg)](15-gates.svg)

The flat version failed a default-delay read at row 2,048, slot 6. The unit-delay control passed. The routed child composed with the original mapped ICU also passed. Parent A failed its delay check at row 2,047. Parent B combined routed parent and slot gates and passed all rows at default delays. Flipping the low bit of the first write caused the expected mismatch at row 0, slot 0.

[![A page crossing takes two delay cycles and a stall](16-wave.svg)](16-wave.svg)

The new parent B replay samples 1 ns after each falling edge. It captures 32,768 issued rows, 30 delay cycles and 128 injected stalls. Each column is 10 ns apart. The bench stalls on row 2,048 before allowing issue. The [readback table](trace.md#crossing) includes the complete 144-bit words before and after the crossing.

[![The old flat read returned the preceding slot word](17-bits.svg)](17-bits.svg)

The [archived flat diagnostic](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/docs/native_imem_gate.json) returned the preceding word of the same slot. It differs from the target by 65 bits. This identifies the stale value. The observation alone cannot attribute the fault to a specific clock buffer.

<a name="scope"></a>
## 10. What remains open

[![Global routing and gate replay answer different questions](18-evidence.svg)](18-evidence.svg)

The two OpenROAD timing corners use estimated global-route parasitics. The archived flat and parent constraints exclude paths from `rst_n`, so the coverage reports do not establish reset recovery or removal. Functional gate replay uses a 10 ns clock with default delays and no SDF. The next physical steps include fixing parent setup, hold and slew, detailed routing, DRC, parasitic extraction, multi-mode multi-corner analysis and annotated replay. ASAP7 is predictive. These measurements support no production or full-chip sign-off claim.

[Measurements](measurements.md) · [Pin and word traces](trace.md) · [Engineering archive](https://github.com/docluka77/groq-lpu-lpx/blob/31257a80bb4d1bd2ad085560130c272dd2a698b1/docs/NATIVE_BANKS.md) · [Home](../../README.md)
