# Host and VLIW writes to the same MEM slice

The former LPU selected one writer before bank decode. Even when the SoC
approved a host transfer to a free bank, that mux discarded an issued
stream write to another bank. It could also feed the host address into the
stream AGU. The same VCS stimulus on both revisions reproduced the fault.

| LPU test | Wrong payloads / reads | Missed same-bank conflicts / checks |
|---|---:|---:|
| `0e4bb3b` | 10 / 26 | 2 / 2 |
| Independent host request at each MEM | 0 / 26 | 0 / 2 |

Both the inferred and the compact ASAP7 model passed the new test.
The test drives the fabric and executes 144-bit instructions to read the
data back. Both hemispheres run the same sequence. Host addresses bypass
the AGU. Each bank now selects the host full word, a stream write or a read
in that priority order. Host and stream have separate SECDED encoders.
Disjoint banks can perform all three operations together. A same-bank
collision at the LPU raises the existing conflict output. The rejected
stream write does not step its AGU. The LPU has no replay for a rejected
command. The stand-alone MEM defaults to `HOST_WRITE_PORT=0`. Both LPU
instances enable it. The SoC interface and scheduled latency are unchanged.

The SoC predecodes the two MEM bank operands on the IMEM side of the
issue mux. Each side qualifies the occupancy vector with the existing
issue bit before looking up the DMA and KV banks. Four-state behavior for
unknown issue and out-of-range queries is checked separately in VCS.
Two-state SAT compares both historical equations and an independent
opcode/operand model. This only proves the combinational reservation rule.
The old write mux was deliberately changed.

## Verification

On WSL Ubuntu 24.04, host `HC-202609011030`, the run archive is
`/home/ubuntu/groq_runs/recovery_e5565ee/arb01`. CPU 17 ran the checks
serially, with CPU 16 reserved for the chip map or STA. Library threads and
build jobs were set to one. No GPU was used.

- VCS X-2025.06-SP1 checked 278,534 four-state cases (3 and 4 banks).
  Yosys 0.53+81 proved both reservation properties for 2/4/8 banks at
  3 address bits and 4 banks at 10 bits. Eight banks exercises only the
  local encoding. The end-to-end compiler does not acquire eight-bank support.
- The DMA bench sent 5 descriptors and 15 beats, observed 14 stall cycles,
  exercised 2 parity errors with explicit retransmission and 2 denied KV
  requests. It uses the actual DMA and reservation RTL with a test arbiter.
  Denial on this interface gives no guarantee of later KV service.
- The independent MEM model checked all eight macro inputs, including
  both 72-bit codewords, AGU selection and step requests. The reset and
  next-cycle read-valid properties vary all bank power controls and MBIST.
  All 20 SAT checks passed across stream-only, dual-writer, masked ASAP7
  and compact ASAP7 elaborations. The models use four banks of depth 8.
  They stop at the macro boundary. The mask regression also passed
  four sets of 1,024 checks and the separate six preservation proofs.
- Formality X-2025.06 verified both outputs of `groq_mem_bank_claim`
  against DC X-2025.06-SP4 with class.db and native SVF, and both against
  the Yosys ASAP7 map. Each had zero unmatched points. These are block checks.
- Both unfiltered Verilator 5.054 `-Wall` chip CDC configurations passed.
  VCS/UVM passed 6 chip seeds and 6 seeds in each of the two cluster modes
  with inferred storage. The same 18 cases also passed with the external
  ASAP7 RAM model. The full-layer cluster program still uses 569 cycles
  with the two-cycle MXM schedule. The Stories260K software service
  self-test, SG13G2 macro seed 9601, and turbo schedule bounded assertions
  and covers (40 scheduler steps and 16 dual-bank steps) passed.
- The stand-alone SRAM Accellera UVM 2020.3.2 suite used Verilator 5.054
  with its own UVM flags, including `-Wno-fatal`. The clean run checked
  2,729 transactions, 300 SEC, 256 DED, 64 conflicts and one MBIST, with
  zero mismatches and 100% of the defined functional bins. The build
  emitted five TIMESCALEMOD warnings. The injected
  defect produced 16 mismatches. This bench ties the host port off.

## Nominal memory timing

OpenSTA 2.6.0 used the predictive ASAP7 TT libraries, ideal 1,200 ps
clock, 120 ps input/output delays and no routed wires. The 4-bank MEM
has 2,048 rows per bank. The host test constrains all 142 additional bits.
The reported area includes the RAM models. The nominal SS RAM file
matches TT after renaming the library, so no independent slow corner
is available for this experiment.

| Binding | Host | Macros | Area (µm²) | Worst max slack (ps) | Into RAM (ps) | From RAM (ps) |
|---|---:|---:|---:|---:|---:|---:|
| Byte masks | 0 | 72 | 243160.6151 | −2809.8384 | −2054.5161 | +235.7331 |
| Byte masks | 1 | 72 | 243213.8467 | −2297.3218 | −1023.1244 | +251.2638 |
| Full words | 0 | 16 | 55264.1415 | −2204.6892 | −1488.3483 | +232.1109 |
| Full words | 1 | 16 | 55340.3803 | −2162.4084 | −939.2474 | +217.2380 |

In the full-word binding, adding the port costs 76.2388 µm². Worst slack
from host enable, bank, address and data into RAM is +262.4204, +252.9229,
+539.9540 and +613.5266 ps respectively. The corresponding masked
slacks are −165.6735, −180.6986, +391.4199 and +596.0004 ps. The full-word
readback path to `stream_out_data[100]` still fails by 2,162.4084 ps.
MBIST enable to the RAM fails by 939.2474 ps. The stand-alone compact
strobe input has −59.8710 ps slack and is tied low inside the LPU.
Every configuration was mapped independently, so these comparisons also
include optimizer variation. None of these estimates are routed.

## Qwen projection cross-check

The model host `rgsver` (`node02`, CPU 57, one thread) generated 160
inputs using the same `prepare.py` as the WSL checkout and existing
Qwen2.5-1.5B weights. The local run used the original UVM test, seed 9961,
and unchanged NumPy acceptance checks. Only model inputs, metadata and
hashes crossed hosts. The first local attempt lacked safetensors and the
checkpoint. Both that log and the successful replay are retained.

| Projection on embedding rows 1000–1015 | Auto-promoted | Score cosine | Score SQNR (dB) |
|---|---:|---:|---:|
| Layer 0 hot K block, peak 318.269 | 100% | 0.999997 | 51.06 |
| Layer 4 weights, normalized embeddings as proxy input | 0% | 0.992952 | 18.29 |

Minimum rotation and involution cosines were 0.999995 and 0.999997.
The RTL under test is the BF16 FWHT and KV quantizer. Embedding lookup,
normalization, Q/K projection and score comparisons use software. These
samples do not measure full inference, perplexity or throughput.

## Remaining cases

The chip currently masks conflicting KV pulses without a retry FIFO.
Sleep and MBIST ownership also require explicit admission control. The
bank reservation comes from superlane zero. Independent issue divergence
needs protection before promising broadcast completion. The stream
read AGU still advances on a request even if a collision suppresses its
read. Arbitrary byte updates with ECC need read-modify-write or an
explicit full-word contract. Scheduling and software must avoid these
cases until each has a verified protocol.

## Replay

From the repository root with the [WSL environment](WSL_RECOVERY.md)
configured, choose a fresh run directory, set `OR_CPUS` to one available
CPU and use one build job. Keep the PDK and models outside Git.

```bash
set -euo pipefail
f=$PWD/synth/dc_fm_openroad
mkdir "${run:?choose a new run archive}"
bash "$f/run_step0.sh" "$run/chip"
bash "$f/prove_mem_bank_claim.sh" "$run/claim"
bash "$f/prove_mem_host_ports.sh" "$run/ports"
bash "$f/run_mem_claim.sh" "$run/merge"
GROQ_CLAIM_ASAP7_MODEL="$ASAP7_PDK/verilog/fakeram7_2048x39.v" \
  bash "$f/run_mem_claim.sh" "$run/merge_asap7"
bash "$f/run_mxm_ctrl_lec.sh" "$run/dc" groq_mem_bank_claim
bash "$f/run_mxm_ctrl_asap7_lec.sh" "$run/asap7" groq_mem_bank_claim
bash "$f/prove_sram_mask.sh" "$run/preserve"
bash formal/turbo_schedule/run.sh "$run/turbo"
for h in 0 1; do
  GROQ_MEM_HOST_WRITE_PORT=$h bash "$f/run_sram_mask.sh" "$run/probe$h"
  bash "$f/run_sram_mask_sta.sh" "$run/probe$h" "$run/sta$h"
done
python3 -B uvm_tb/uvm_sram_mem/run_uvm_sram_mem.py --jobs 1 --out "$run/uvm"
```

The last command expects `VERILATOR` and `UVM_HOME` (the directory
containing `src/uvm_pkg.sv`). Use the matching coverage executable and
avoid a stale `VERILATOR_ROOT`. For SG13G2, point `VIEWS` at the three
functional models. When the weight host differs from the simulation host,
run these commands on the weight host with `GROQ_MODELS_DIR` set.

```bash
prep="$PWD/uvm_tb/vcs/fwht_kv_commercial/prepare.py"
mkdir "${inputs:?choose a fresh vector directory}"
(cd "$inputs" && sha256sum "$prep" "$GROQ_MODELS_DIR/qwen2.5-1.5b/"{config.json,model.safetensors} >receipt.log &&
 python3 -B "$prep" "$PWD" >>receipt.log &&
 sha256sum fwht_kv_vec.txt bench_meta.json receipt.log >vectors.sha256)
```

Transfer these four files to the simulation host. The optional flag checks
the ordered manifest, generator digest, model, count and BF16 stimulus
against all 160 reference rows. A local model run omits that flag.

```bash
python3 -B uvm_tb/vcs/run.py --jobs 1 --out "$run/fwht" \
    --fwht-vectors "$inputs" sg13_sram_macro fwht_kv_commercial
```
