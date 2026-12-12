# Stories260K head on eight simulated LPUs

The workload uses the complete 512 by 64 tied embedding matrix from
Stories260K. Point `STORIES_MODEL` at the directory with the original
`stories260K.bin` and `tok512.model`. The fixture generator checks both
hashes. No weights or tokenizer files are included here.

## Execution boundary

PyTorch runs tokenization, the five FP32 decoder layers and final RMS
normalization on the CPU. It recomputes a causal prefix on every round.
The head uses symmetric INT8 weights with a single matrix scale and
symmetric INT8 activations with one scale per input. This preserves
token ranking within a row. The monolithic signed 64-wide dot product
is computed independently for each output. Only DMA operands enter the
RTL. Golden planes, scores and token IDs stay in the testbench.

The UVM host programs MEM_W and issues the tiled schedule. One tile
covers 32 vocabulary entries. Chips 0 through 3 handle the first 16
entries and 4 through 7 handle the next 16. Four K=16 shards feed each
group. Each chip sends to the next chip through the existing scheduled
C2C datapath and reads the result back from MEM_E. The check covers all
eight ports, each transfer at issue plus 26 clocks, every returned byte,
the signed reduced logits and the running argmax. A successful final
tile retires a greedy token. Equal scores select the lower vocabulary ID.

The optional ACC_BYTES mode of groq_matvec_cluster uses project-specific
PREC_ACC_BYTE with VXM_QUANT_CLIP to select a byte from each accumulator.
Three dot evaluations per shard transport bytes 0, 1 and 2. A signed
16-product INT8 dot has magnitude at most 262144 so this transport is
lossless. Retiring a rounded INT8 result per shard would lose information.
Default Q5 operation remains available unchanged. The gather joins eight
ports in order, validates source and tag, reconstructs signed partials,
sums in 32 bits and holds both logits and top ID under backpressure.

## Reproduction

Use VCS/UVM, PyTorch CPU, NumPy and sentencepiece. Choose unused build
and feedback directories.

```sh
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
python3 -B uvm_tb/vcs/run.py stories_head --jobs 1 --out "$OUT"
python3 -B uvm_tb/vcs/stories_head/feedback.py "$OUT/stories_head" "$FEEDBACK" --rounds 8
python3 -B uvm_tb/vcs/stories_head/diagnose.py "$FEEDBACK"
```

Seed 8890 checks the first 16 positions of one prompt. All 8192 signed
scores and all 16 integer argmax results matched. These 16 also agreed
with FP32. Seeds 8891 and 8892 require detection of a single corrupted
expected logit and a swapped partial plane.

The separate 8893 run drives 16 different prompts in one process with
one cold reset. A host handshake between rounds prevents speculative
inputs. The host reads the actual sampled IDs from the simulator and
appends them to all 16 histories before computing the next activations.
It generates exactly eight steps per stream even if EOS appears.
The diagnostic reconstructs every history from the logged RTL responses.

| Quantity | Eight rounds |
| --- | ---: |
| Generated tokens | 128 |
| Exact integer logits | 65536 / 65536 |
| Tagged plane transfers | 49152 |
| Injected CRC events with recovery | 4096 |
| Stalled output cycles | 12470 |
| Measured RTL clocks | 81047 |
| FP32 top-1 agreement on identical prefixes | 124 / 128 |
| Mean absolute dequantized logit error | 0.053536 |
| Maximum absolute dequantized logit error | 0.350586 |

Quantizing only the inputs changed one top ID. Quantizing only the
weights changed three. In the joint run, two discrepancies were also
seen with weights alone, one with either change individually and one
only when both were applied. Each observed ID matched the integer model.
These short prompts do not establish perplexity or general model quality.

The clock count includes DMA, repeated evaluations, queueing and drain.
The simulator blocks during CPU work between batches. This is a hybrid
decode experiment. It does not measure wall-clock inference speed on
a complete hardware decoder. The host and scheduled matrix service
remain separate from the general SEND fabric.

## Bounded reduction proof

Run `bash formal/head_reduce/run.sh "$NEW_PROOF_DIR"` from the repository
root with Yosys, slang and Bitwuzla. The nine-step check drives a single
row and two consecutive tiles. Each half contains 16 tied columns with
two independent signed 20-bit nonzero-capable shard inputs. The halves
exchange scores in the next tile. Assertions check signed reconstruction,
all 32 results, stalled plane handshakes, tile order and the lowest-ID
tie rule. A cover requires both sums to be negative and the earlier
winner at ID 16 to survive the tie. This bounded scenario complements
the full matrix simulation.
