# Isolate matrix residency in feedback decode

Run from the repository root using the same Stories260K model and
functional SG13G2 SRAM views as decode_steady.

```sh
python3 -B uvm_tb/vcs/run.py decode_residency --out paired --jobs 1
```

Both runs use the same VCS binary, seed 8940, 16-lane pool, one active
user, 15 prompt positions and 17 feedback positions. The initial image
is identical. The control then rewrites only the matrix words before
each feedback request. It uses the DUT load port at one 128-bit word
per cycle for 131 tiles of 128 words. The test checks the actual SRAM
write enable, tile, shard and row on every beat. It keeps the KV state,
scales and embeddings intact. The backpressure generator advances only
on non-reload cycles so the two runs see the same stalls.

| Mode | Matrix rewrites in words | Feedback cycles | Tokens/Mcycle | All cycles |
|---|---:|---:|---:|---:|
| Serial reload | 285,056 | 460,453 | 36.92 | 641,278 |
| Resident | 0 | 175,397 | 96.92 | 356,222 |

The feedback interval starts immediately after the last prompt
retirement and ends at the final retirement. Both traces pass
176,768 stage checks and 16,384 logits, with 2,910 stall cycles each.
Subtracting observed writes aligns every grant, token and retirement
cycle. The resident trace also matches the original 8940 case exactly.
The checker rejects a missing load, a short load and a wrong position.

The 2.6252x rate ratio is relative to this explicit serial reload
policy. The control rewrites identical weights in the same SRAM.
It does not model a different device, overlapped host transfers,
off-chip latency, a requirement to evict weights or a clock rate.
Keep this comparison separate from the 16-user scaling measurement.
