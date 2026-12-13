# Eight-chip matrix schedule and lifetime checks

This generator targets the resident-weight accumulator-byte kernel in
groq_matvec_cluster. It assumes one-cycle issue slots, fixed propagation,
a permutation of destinations, an always-ready reducer and no extra link
latency. It does not compile arbitrary graphs. It computes dispatch
offsets from the dependency arcs, then searches power-of-two issue
intervals and weight warm-up offsets. It rejects producer/consumer
misalignment, port collisions, early issue, overwritten accumulator
reads and return FIFO exhaustion. The generated values reproduce the
existing fast schedule. The measured speedup compares the two hardware
modes, not the cost of generating instructions.

From the repository root with Yosys/slang, Bitwuzla and VCS configured,
use fresh paths for each run.

    python3 -B formal/matvec_schedule/schedule.py
    bash formal/matvec_schedule/run.sh proof_out
    python3 -B uvm_tb/vcs/run.py scheduled_pool --out slots_out --jobs 1

Use --write on schedule.py to regenerate the marked constants. The
40-step bounded proof checks the actual retirement port with symbolic
requests and abstract 32-bit values, including wrap and 14 credits in
flight. The independent UVM monitor observes eight real chip paths from
fetch to +27 return, checking slot occupancy, the 512-bit snapshot,
byte index, destination, east memory address, tag, source and payload.
The decode scoreboard checks arithmetic. The three scheduled tests
include slot reuse and uneven quotas. The stored event digests include
admission, batch, replacement and per-token retirement timestamps.

For an equivalence check supply rtl/groq_matvec_cluster.sv from parent
d48fb85d270e69d6ca71fcd803fe9f48c1c137c0 as old.sv. The checker
requires identical source after constant substitution except for the
issue grid. It proves that grid with Yosys SAT for every tick and mode.

    python3 -B formal/matvec_schedule/compare.py old.sv grid.sv

The two long runs were already executing on the prior binaries without
the extra slot monitor. To repeat, use decode_steady and decode_rolling
binaries with the same vector directory and run each in a separate work
directory. Generate that directory with stories_decode/vectors.py using
--pool --steps 512. Pass +UVM_TESTNAME=batch_test +ntb_random_seed=8943
+USERS=16 +STEPS=512 +CLEAN and +DIR pointing at that shared directory.
Then run the command below. The comparison excludes the 15 prompt
positions, measures from final retirement at position 14 through final
retirement at 511, and checks 7,952 user token gaps. Rates are simulated
tokens per million clocks, with no clock frequency assumption.

    python3 -B formal/matvec_schedule/long_pair.py vectors steady.log rolling.log
