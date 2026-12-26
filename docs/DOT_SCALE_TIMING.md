# Mode 5 correction on the reduced ASAP7 chip

The corrected [DOT RTL](DOT_E4M3.md) is the functional baseline.
On the same 1200 ps core SDC its worst pre-placement path goes from
`csr_dot_mode[0]` to the sum register driven by `tree_sum_comb[28]`.
The new map lost 31.4250 ps TT and 65.5940 ps SS on this metric.
Neither corner closes setup.

The three flat netlists below use the same single-superlane top, reduced
memories, tree policy and predictive ASAP7 timing libraries. GB is the
[MEM baseline](MEM_ADDRESS_PRESELECT.md). C is the historical
[signed-left trial](DOT_PRESELECT.md#trial-c-with-sign-before-left-alignment).
S is the corrected production source at `a01898d`. Only GB and C share
the earlier mode 5 numeric contract. S was built from an isolated
working tree based on `780e041`. Its 32 map inputs were rechecked against
the committed corrected version. The trial patch is absent from S.

## Measured before placement

| Core group | GB | C | S |
|---|---:|---:|---:|
| TT WNS (ps) | −955.0883 | −747.3164 | −986.5133 |
| SS WNS (ps) | −2048.9241 | −1672.6255 | −2114.5181 |
| TT failing endpoints | 12,482 | 12,490 | 12,499 |
| SS failing endpoints | 33,866 | 33,899 | 33,946 |
| TT negative endpoint sum (ps) | −1,330,152.7013 | −1,531,225.8970 | −1,332,967.8835 |
| SS negative endpoint sum (ps) | −15,998,486.0020 | −16,351,516.3758 | −15,993,108.0850 |

S has 784,558 mapped instances at 103,724.35074 µm² and 45,529 added
buffers at 8,336.88774 µm². The sum is 112,061.23848 µm² before ties.
The core hold margins are +42.3979 ps TT and +62.6402 ps SS.
Host setup/hold slack is +1922.5621/+46.6328 ps TT and
+1758.4227/+67.2266 ps SS. Both corners have zero reported transition
and capacitance violations. The worst recovery/removal margins are
+959.9679/+133.3149 ps TT and +847.7304/+201.4131 ps SS.

| S directed setup search (ps) | TT | SS |
|---|---:|---:|
| MBIST | +277.6266 | −186.8510 |
| ICU | −62.0258 | −702.8831 |
| MXM product | +55.0427 | −529.0166 |
| MXM reduction | −68.8633 | −712.8649 |
| Telemetry | +217.0385 | −225.7277 |

The endpoint census found 87,536 DFF data pins, 40 constants, eight
Gray CDC exclusions and zero unaccounted pins. Formality X-2025.06
passed 584,360 comparison points on the buffer insertion cut. The cut
checks connectivity across the inserted trees. Full-chip uncut
RTL-to-gates equivalence is open. These runs used ideal clocks and
zero interconnect RC. No placement, routing, extraction, power or
production signoff result is implied.

## Locating the extra negative slack

[The analysis script](../synth/dc_fm_openroad/group_chip_slacks.py)
checks the input netlist and both endpoint reports against their digests.
It uses one worst path per endpoint. Register labels come from QN,
the named output of its direct inverter, or the D input traced back
through buffers. They are signal-based estimates of ownership. The
33,906 unknown S captures stay in the totals. Paths with equal slack
are ordered by endpoint and then startpoint.

| Negative endpoint sum (ps) | GB | C | S |
|---|---:|---:|---:|
| TT named DOT captures | −42,612.9472 | −33,076.0544 | −40,972.9533 |
| SS named DOT captures | −125,820.5588 | −104,832.7681 | −116,896.6901 |
| TT dominant row launch set | −1,088,939.8999 | −1,291,449.8670 | −1,090,521.6381 |
| SS on those TT endpoints | −8,494,779.8792 | −8,794,510.1952 | −8,499,328.9796 |

In each map, the dominant set includes all TT failing endpoints reached
by the single most frequent TT launch pin. The script follows these
same endpoint IDs into SS **within that map**. It never matches flat
cell IDs between synthesis runs.

* GB and C each have 11,520 such endpoints driven by
  `u_imem.gen_predecode.gen_fetch[1].row_hit[3]` in both corners.
  C's TT deterioration of 202,509.9671 ps in this set exceeds the
  net loss of 201,073.1957 ps. Its DOT captures improved. Changes to
  mapping and fanout elsewhere can dominate total slack even for an
  edit confined to the DOT engine.
* S has 11,513 such endpoints. Its TT source is row 2. In SS these
  endpoints still fail but their worst launch pins all change.
  There are 576 named bank read-data captures on each side. The
  remaining 10,361 have no usable net label. The total resembles
  SRAM storage and readback, but the anonymous pins cannot be assigned
  to SRAM from this information alone.
* In S, 61 of the worst 100 captures are labeled DOT and 39 FWHT at
  each corner. The worst directed MBIST report ends at `_0935856_/D`.
  The same endpoint also appears in the TT dominant set. Its detailed
  MBIST path crosses the west bank block, DMA ready, east DMA write,
  and the east bank 2 address selector. The startpoint differs from
  the row launch, so the complete row path needs independent tracing.

## Reproduction

The run used logical CPU 16 for Yosys 0.53+81, OpenSTA 2.6.0 and
Formality on WSL host HC-202609011030. The attribution scan ran on
CPU 17. The measured records are under `dot_scale_corrected` in
[ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json).
Local logs under `/home/ubuntu/groq_runs/recovery_e5565ee/dot01` use
`mapS`, `treesS`, `groupsS`, `dualS`, `bufproofS` and `attrS.json`.

Use the chip commands at the end of the [replay instructions](DOT_PRESELECT.md#replay)
on corrected production sources, without any trial patch. Set
`OR_REPLAY_SDC` to the frozen MEM SDC, select one allowed CPU in
`OR_CPUS`, and enable `OR_FETCH_ROWS=1`, `OR_BANK_ENDPOINTS=1`,
`OR_TREE_DIAGNOSTICS=1` and `OR_ALL_SYNC_RESETS=1`. After the
group search run the following in each result tree.

```bash
f=synth/dc_fm_openroad
taskset -c "$OR_CPUS" python3 -B "$f/group_chip_slacks.py" \
  "$OUT/trees/groq_lpu_chip_top_mapped.v" "$OUT/groups" > "$OUT/attribution.json"
```
