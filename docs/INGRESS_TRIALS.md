# KV write qualification and AXI parity timing trials

Both patches remain experimental. The KV change lost TT setup margin.
Moving parity generation improved its intended FIFO paths but reduced
chip setup margin at both corners and added 128 host flops. Neither
patch changes production RTL. The trials use different control designs.

## Paired measurements

On HC-202609011030, Yosys 0.53+81 and OpenSTA 2.6.0 ran on logical
CPU 16. VCS X-2025.06-SP1 tests used CPU 17. The reduced single-superlane
top uses predictive ASAP7, a 1200 ps core constraint, ideal clocks and
zero interconnect RC before placement. Each pair differs in one of 32
hashed mapping inputs. Library, SDC, tree settings and timing report
scripts match within each pair. The [measurement file](../synth/dc_fm_openroad/ppa_measured.json)
records hashes and path counts under `ingress_trials`.

| Variant | Mapped cells | TT WNS (ps) | SS WNS (ps) | TT failing endpoints | SS failing endpoints | TT negative sum (ps) | SS negative sum (ps) |
|---|---:|---:|---:|---:|---:|---:|---:|
| Corrected DOT control S | 784,558 | −986.5133 | −2114.5181 | 12,499 | 33,946 | −1,332,967.8835 | −15,993,108.0850 |
| S + local KV qualification | 784,396 | −988.7114 | −2097.2334 | 10,627 | 33,756 | −542,026.0090 | −13,839,403.0627 |
| [Local DMA grants GA](DMA_LOCAL_GRANTS.md) | 784,712 | −963.3474 | −2066.3027 | 11,822 | 33,938 | −910,203.5971 | −14,892,403.5949 |
| GA + parity stored in FIFO | 785,276 | −973.9157 | −2078.3503 | 11,018 | 33,938 | −522,631.2143 | −12,839,087.0843 |

Cell counts are RVT instances before buffer insertion, excluding 654 Yosys
`$scopeinfo` records per design. Timing uses the buffered netlists. Each
core group has 87,180 data endpoints. The worst SS capture in both trials
is still driven by DOT `tree_sum_comb[28]`. Changes to that unrelated cone
are sensitive to remapping. Core hold WNS stayed +42.3979 / +62.6402 ps
TT/SS. The reported host setup and hold, reset recovery and removal,
max slew and capacitance checks had zero violations. The buffer-tree
Formality cuts passed 583,618 points for KV and 584,836 for AXI. These
comparisons cover only the insertion of buffers. Full-chip RTL equivalence,
routed setup closure and production signoff remain open.

## KV experiment on 2640e44

The [KV patch](../synth/dc_fm_openroad/kv_side_trial.patch) preserves the
common queue grant and qualifies each physical write with the local
reservation. An unknown hemisphere retains the original merge. The
extracted combinational logic passed six SAT checks and six reachability
witnesses at 2, 4 and 8 banks. A swapped hit failed. VCS checked 196,610
four-state vectors at 3 and 4 banks and detected two incorrect merge
controls. KV ingress simulations at 1, 2 and 4 lanes each committed 30
of 35 accepted operations and flushed five. The reduced top gained
17.2847 ps at SS but lost 2.1981 ps at TT. The effect of combining this
patch with GA is unmeasured.

## AXI experiment on 8f81f84

The [AXI patch](../synth/dc_fm_openroad/axis_parity_trial.patch) writes
16 parity bits beside each 131-bit asynchronous FIFO word. The read side
applies the TUSER fault bit. DMA still checks payload parity independently.
The synchronous bypass retains combinational parity. The census checks
the host-side logic feeding all eight rows. There are 1,176 FIFO storage
flops versus 1,048. Host timing endpoints increase from 1,062 to 1,190.

| Fixed launch from read pointer bit 2 | GA | Trial |
|---|---:|---:|
| TT worst slack (ps) | −131.9094 | −35.3774 |
| SS worst slack (ps) | −809.4681 | −663.8334 |
| TT failing endpoints | 10,850 | 720 |
| SS failing endpoints | 20,865 | 20,836 |

This search pins the launch and measures 21,222 endpoints per corner
in both netlists. Searching only for endpoints whose worst path happens
to start at a FIFO pointer would reduce the sample from 21,079 to 9,497
and misleadingly report positive trial TT slack.

The first two formal harness attempts failed to model the initial reset.
The final harness uses a separate formal reader for the initial assumption
that both resets start asserted. The SMT model contains one assumption
and 144 assertions. Induction verified byte parity in every row and at the
output. Both covers reached step 13. The synchronous check is bounded to
20 steps. These checks leave ordering and physical CDC timing outside scope.
The differential VCS run retired 4,354 synchronous and 4,356 asynchronous
transactions with 16 reset discards in the asynchronous case. Forcing
payload bit 37 produced the expected syndrome `0010`.

## Reproduction

Use a separate clean checkout of the stated commit for each patch.
Set `PATCHES` to the absolute directory holding the archived patch files
and use a fresh `OUT` for each run with the project tool environment.
The two patch round trips reproduced all hashed synthesis and focused
verification inputs byte for byte.

```bash
set -euo pipefail
: "${PATCHES:?patch directory}" "${OUT:?output directory}" "${OR_CPUS:?one CPU}"
f=synth/dc_fm_openroad
mkdir -p "$OUT"
case "$(git rev-parse HEAD)" in
  2640e4418187f60de08a02dda12d94963c867ea8)
    git apply "$PATCHES/kv_side_trial.patch"
    bash "$f/prove_kv_side.sh" "$OUT/proof"
    for lanes in 1 2 4; do
      KV_TEST_LANES="$lanes" bash "$f/run_kv_ingress.sh" "$OUT/kv$lanes"
    done ;;
  8f81f8494cd887b8a4164d1e095f5c5bdf9534b9)
    git apply "$PATCHES/axis_parity_trial.patch"
    bash "$f/run_axis_parity_diff.sh" "$OUT/diff"
    taskset -c "$OR_CPUS" python3 -B "$f/test_chip_census.py" -v
    for task in prove cover; do
      taskset -c "$OR_CPUS" sby -d "$OUT/$task" formal/axis_dma_bridge/axis_fifo_parity.sby "$task"
    done
    taskset -c "$OR_CPUS" sby -d "$OUT/sync" formal/axis_dma_bridge/proof.sby ;;
  *) exit 2 ;;
esac
bash "$f/run_step0.sh" "$OUT/step"
taskset -c "$OR_CPUS" python3 -B uvm_tb/vcs/run.py --jobs 1 --out "$OUT/uvm" lpx_mxfp8_dma prog_cluster
```

Both trials passed Verilator 5.054 raw `-Wall` at CDC 0/1, server self-test,
seven chip cases, six programmable cluster cases and the LPX positive
and named negative controls. Follow the [chip commands](DOT_PRESELECT.md#replay)
for each control and candidate and run the [fixed-launch check](DMA_LOCAL_GRANTS.md)
on the GA and AXI pair. The WSL archive under `recovery_e5565ee/dot01` uses
suffixes S, KS, GA and AP for the four map, trees, groups, dual and bufproof
directories. Additional evidence is in `kvSide_sat1`, `kvSide_ingress{1,2,4}`,
`axisParity3`, `apDiff1`, `rdGA` and `rdAP`.
