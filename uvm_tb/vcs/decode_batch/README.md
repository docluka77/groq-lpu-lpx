# Stories260K shared eight-chip decode

groq_decode_batch accepts either nonempty subset of two independent
requesters at an idle boundary. Keep a request and its metadata stable
until granted. Hold stress_crc_i low for normal operation. Initialize
the 28,525-word image once before requesting work and restart both
contexts before reusing the engine with new weights. Feedback uses
each user's prior greedy token. Slewing the load port during execution
is an error. A full 512-position history requires restart.

Each lane owns its nonmatrix decoder and context. The eight-chip
MXM/VXM/PCS datapath is shared. The scheduler freezes membership until
all 16 output blocks for each request retire. It waits for both lanes
at each matrix rendezvous, even with different attention lengths. A
single request needs three byte planes per chip. A pair uses six.
Each shard stages 16 resident weight rows into MEM_W, followed by one
activation row per active user. This removes host weight DMA between
tiles, but local staging remains. The design still has head-of-line
blocking, parallel control state and replicated nonmatrix data. It
does not support arbitrary mid-token admission.

## Reproduction

Use the same STORIES_MODEL and Python dependencies as stories_decode.
Run from the repository root with fresh output paths.

```sh
B=uvm_tb/vcs/decode_batch
python3 -B uvm_tb/vcs/run.py stories_decode stories_decode_network decode_batch --out run --jobs 1
python3 -B "$B/score.py" run/decode_batch run/stories_decode/*8910*/sim.log run/stories_decode_network/*8912*/sim.log
python3 -B "$B/mutate.py" run/decode_batch mutation
python3 -B "$B/memory.py" memory
bash formal/batch_reduce/run.sh proof
```

The VCS monitor checks 46 stage events, 5,524 integer values, 512
logits and 16 running winners per request against independent full
matrices. It checks issue width, origin and cyclic destination, tag,
commit at +26, response at +27, CRC at +12 on selected transfers and
output stability under stalls. Seed 8922 pauses user 1 after its first
two requests, advances user 0, then resumes paired execution with
unequal histories. Each user supplies 15 tokens, then three feedback
inputs with a poisoned host ID. The first generated prediction comes
from prompt position 14. The mutation test changes one stored sign
bit before loading and requires detection at the first QKV lane.
The 17-step bounded check exercises one row, a pair and one row
under arbitrary output stalls, including rejection of a bad tag.

## Measurements

On the same four requests, including model load, randomized sink stalls
and drain, the original network took 307,850 cycles and 201,216
source transfers. Seed 8920 used 77,146 cycles and 12,576 transfers
with single-row scheduling. Seed 8921 used 56,151 cycles and 12,576
transfers with paired scheduling. Local MEM_W writes fell from 71,264
to 37,728. Both stress tests inject one CRC event per chip per tile,
so sharing the tile also halves injected events from 4,192 to 2,096.
With injection disabled seed 8923 used 56,128 cycles and zero replays.
Seeds differ in sink stalls. These are transaction-level RTL cycle
measurements, without a frequency, area or silicon throughput claim.

Yosys with the slang frontend and the child modules blackboxed infers
eight 2,096 by 128 memories in the controller, totaling 262 KiB. Each
has one asynchronous read and one clocked write. A synchronous macro
implementation would require latency alignment and a new timing run.
