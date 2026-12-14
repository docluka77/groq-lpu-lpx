# Eight-chip tail preload, 16 users by 512 positions

With VIEWS pointing at the SG13 SRAM models and STORIES_MODEL at the
Stories assets, run these from the repo root with a fresh output path.

    python3 -B uvm_tb/vcs/run.py tail_long --jobs 1 --out "$OUT"
    bash formal/matvec_schedule/run.sh "$OUT/schedule"
    bash formal/matvec_schedule/tail.sh "$OUT/restart"

The suite builds scheduled_top with ROLLING_TEST and TAIL_TEST. Its
default checker requires every position from every user, all 512 full
batches and all eight chips drained. To compare with an existing dense
run, use the identical vectors and seed 8943 and run

    python3 -B uvm_tb/vcs/tail_long/check.py "$OUT/tail_long" "$OUT/tail_long" "$DENSE_LOG"

The checker writes tail_long.json. The paired node02 experiment used
the same saved image, five layer files and 16 fixed-point streams for
both schedules. The candidate was compiled and run with VCS X-2025.06-SP1
and UVM 1.2. The previously captured dense trace used VCS-MX O-2018.09-SP2.
Compare simulated cycles, not elapsed time. The saved JSON includes hashes
of all 22 input files and the position-sorted token stream.

In the clean, fully occupied workload the candidate retired 8,192 of
8,192 requests. It passed 45,252,608 checks and accounted for 25,755,648
transfers. Every chip reported 66,560 restarts and no outstanding preload
or reservation at drain. The barrier-aligned interval from the final
prompt retirement at position 14 through position 511 included 7,952
feedback tokens. It took 10,814,371 cycles versus 12,004,552 for dense,
a throughput ratio of 1.110055. The p99 gap fell from 26,588 to 24,191
cycles. This is not a replay, sparse admission or board-frequency result.
The two 40-step schedule and restart assertion/cover runs also passed.
They do not prove the entire 512-step system.
