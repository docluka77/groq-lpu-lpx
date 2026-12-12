# Incremental Stories260K decode

Use the hash-checked Stories260K and tok512 assets from the head test.
The input image is 28,525 words of 128 bits. The first 17,245 words hold
five complete layer programs. The tied INT8 output matrix starts at
17,245, the final RMS gain at 19,293, embeddings at 19,309 and 512 sets
of rotary coefficients at 27,501. Load the entire image before starting.
Do not change weights while keeping histories from an older model.

```sh
export STORIES_MODEL=/path/to/model
python3 -B uvm_tb/vcs/run.py stories_decode --jobs 1 --out build/resident
python3 -B uvm_tb/vcs/run.py stories_decode_network --jobs 1 --out build/network
python3 -B uvm_tb/vcs/run.py stories_decode_stream --jobs 1 --out build/stream
```

## Execution contract

One request runs all five layers and the head. Two slots have independent
positions and last predictions. A round-robin grant chooses a pending slot
at a token boundary. The design serializes execution within one shared
engine. The history is 2 x 5 x 512 entries, each containing 32 signed K
values after RoPE and 32 V values. Storage is 1,310,720 bytes before any
physical implementation overhead. Only one K/V entry per layer is added
for a token. Attention reads the causal prefix twice for maximum and
weighted normalization. The 512th completed position closes the slot
until restart. The last accepted vocabulary block commits the length
and the new feedback value. Restart ignores stale rows in that slot by
starting again at position zero. Feedback requires a prior prediction.
The model clock is a simulation clock, with no physical frequency claim.

## Verification scope

* stories_decode uses the resident INT8 datapath with eight groups of
  sixteen multipliers. It runs two 15-token prompts including BOS. The
  last prompt position gives the first prediction. For the next 127
  steps per user the host token bus is poisoned and feedback is required.
  That makes 142 inputs per user and 128 generated tokens each.
* stories_decode_network uses the existing groq_linear32 and its eight
  LPUs, DMA, SRAM, MXM, VXM and C2C. The first row is active and the
  remaining rows are padded. Two positions per user exercise increment,
  arbitration and replay. The transfer and CRC monitors check delivery
  cycles against the grant. This is a short integration test.
* stories_decode_stream runs the same full-length workload as the
  resident test using the slower network configuration. Report results
  separately, including whether it has finished.
* A separate full-matrix fixed reference checks 46 intermediate stages,
  every new K/V word, block order, all logits and running winners. The
  monitor checks the KV address sequence, hold behavior, request owner,
  feedback token and exact retirement count. Seed 8911 must fail at a
  mutated attention bit. The second user pauses and resumes while the
  first progresses. The postcheck reconstructs both continuations from
  RTL outputs. FP32 agreement compares teacher predictions on **the same
  integer-generated prefixes**. It is not an independent FP32 rollout.
