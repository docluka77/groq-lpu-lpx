# Stories260K on eight simulated LPUs

Run with VCS/UVM and CPU PyTorch, NumPy and SentencePiece available.
Use the same hash-checked stories260K.bin and tok512.model as the
[head suite](../stories_head). Weights and generated stimuli stay outside
the source tree.

```sh
export STORIES_MODEL=/absolute/path/to/model
python3 -B uvm_tb/vcs/run.py stories_layer --jobs 1 --out build/stories
bash formal/head_reduce/run.sh build/reduce_proof
```

## Command contract

groq_story_layer holds a 16-position window and one programmable layer.
Program configuration words only during idle. Start without continue_i
to embed 16 token IDs. Assert continue_i after loading each following
layer, keeping the residual on the device. A head_i command requires
continue_i and the final normalization and head images. Capture the
winner on the last accepted word of vocabulary block 15 per position.
The greedy comparison is signed and keeps the lower ID on ties.

A feedback_i start with continue_i clear appends the previous position's
winner at append_pos_i (1 through 15). The test primes 15 input positions
including BOS and one unused position. Pass two replaces that final
position with the winner at position 14. Host token inputs are poisoned
on the second pass. The final text comes from observed retirements.

Every matrix multiply uses eight physical RTL paths through DMA, SRAM,
MXM, VXM, C2C and MEM_E. Four K shards feed each of two output groups.
Each partial dot travels as three bytes per lane. The down projection
pads 172 inputs to 192 and accumulates three groups before rescaling.
Q12 residuals use per-position INT8 activation quantization and Q24
weight scales. The tied INT8 head uses a common scale so the raw
integer dot products retain logit order.

## Test contract and limits

* 8900 runs one layer. 8901 runs all five layers and the final head
  twice without resetting, with CRC injection and sink backpressure.
  The two windows contain 16 distinct causal positions in total.
* A monolithic integer oracle computes normalization, projections, RoPE,
  grouped causal attention, residuals and SwiGLU. It checks nine stages
  per layer plus final RMS, every raw logit and every running winner.
  A separate sharded calculation checks every partial byte at the
  destination before reduction, including padded columns. For this
  fixed link setting, CRC is checked at grant +12, commit at +26 and
  visible response at +27. All eight endpoints must agree on timing.
* 8902 flips an expected rotary K bit. 8903 flips a single expected
  packet bit. Each must fail at its intended checker. check.py also
  checks causal prefix stability across all 1,200 retained output words
  and records the trajectory and independent FP32 comparison.
* This functional implementation reloads each layer's parameters and
  recomputes the entire window. It does not yet carry an incremental KV
  cache or perform long-context streaming generation. Normalization,
  attention and activation logic use wide arithmetic and parallel reads.
  Simulation cycles include host loading and stalls. They do not establish
  achievable frequency, area, product throughput or general model quality.
