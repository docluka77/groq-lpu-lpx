# Measuring DOT scale and FIFO grant paths

A worst-path report for a memory endpoint can change launch pins after an
ECO. Use the same launch classes and through nets on each mapping to
detect such changes. The [probe](../synth/dc_fm_openroad/probe_dot_dma.py)
locates cells by function or signal name in each map. It verifies the
SDC, the ten cell libraries and the unrestricted core WNS against the
complete group reports before accepting a result.

## Reference measurement

This is a new OpenSTA 2.6.0 measurement on the archived
[B buffer map](CHIP_DOT_LOADS.md) of `4ab2e8c`. The reduced one-superlane
chip uses predictive ASAP7 RVT, 1200 ps core, 2400 ps host, ideal clocks
and zero wire RC. The search ran on CPU 15 of HC-202609011030 under
WSL 2 Ubuntu 24.04 with one thread. It does not include placement or
interconnect delay. The map SHA-256 and report digests are under
`chip_dot_dma_probe_b` in [the measurements](../synth/dc_fm_openroad/ppa_measured.json).

| Worst core setup slack in ps | TT | SS |
|---|---:|---:|
| Unrestricted | −963.3474 | −2066.3027 |
| 16 scale bits to first-stage DOT sum | −948.6329 | −1979.9602 |
| 256 stream bits to first-stage DOT sum | −958.5628 | −1999.7755 |
| CSR skip control to first-stage DOT sum | −877.3680 | −1936.6238 |
| FIFO address through west write enable | −131.9094 | −809.4681 |
| FIFO address through east write enable | −100.3551 | −759.1314 |
| FIFO address through parity error | +437.0172 | +44.2435 |

The pointer queries use all three read-address bits. The fourth bit is
the wrap bit. Slack includes logic downstream of each through net. It
cannot be interpreted as the delay of the parity computation alone.

## Storage and coverage checks

The [census](../synth/dc_fm_openroad/check_chip_census.py) reconstructs
the host FIFO write conditions from each mapped D cone. It checks hold,
address, valid, ready, field membership, reset connectivity and, when
present, byte parity using exhaustive truth tables. The only accepted
row layouts are 128 data bits plus three metadata bits, with or without
16 parity bits. The B map has eight rows of 131 bits and 32 sum
registers. The audit reproduced 88,242 timed endpoints, 40 constant
outputs and eight Gray crossings, accounting for all 88,290 endpoints.
This check does not establish FIFO read ordering or CDC timing.

Recreate B in its [original worktree](CHIP_DOT_LOADS.md#replay).
From the checkout containing the new audit, with the same PDK and
an assigned CPU, run the following against the preserved B directory.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
b="$OUT/chipB"
m="$b/trees/groq_lpu_chip_top_mapped.v"
taskset -pc "${OR_CPUS:?}" $$
python3 -B "$f/test_chip_census.py"
(cd "$f" && python3 -B -m unittest test_probe_dot_dma)
python3 -B "$f/check_chip_census.py" "$m" "$b/groups"
python3 -B "$f/probe_dot_dma.py" "$m" "$b/groups" "$OUT/probe_b"
```
