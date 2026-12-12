# Reliable eight-port SEND service

`groq_nim_pcs_fabric` connects eight NIM and eight PCS instances. It
provides an explicit offer/accept interface for arbitrary 128-bit sends.
Each source holds its 32-bit tag, destination and data until acceptance.
Round robin arbitrates each destination. One active operation per source
and destination and eight reserved or queued results per destination
bound outstanding work. A simultaneous consumer handshake releases a
credit. A blocked output must eventually resume to guarantee retirement.

| Event | Clock relative to grant |
| --- | --- |
| NIM accepts SEND | 0 |
| PCS encodes payload | 1 |
| Receiver attempts | 2, 4, 6, 8 as needed |
| RealSync target | 9 |
| Successful or exhausted result enters queue | 10 |
| Earliest output handshake | 11 |

A failed CRC triggers feedback to the granted owner using the saved
pre-injection sequence. A soft flush, disable or retrain stops admission
and commits an interruption for each in-flight request on that edge.
Already queued words survive. Only a cold reset discards them. Normal
status 0 carries the original payload, status 1 reports four failed
attempts and status 2 reports interruption. Error data is zero. Status
3 and the sticky fault flag denote a protocol fault and require
investigation. A client can resubmit after retiring a failed tag.

The service uses its own registered feedback path. Raw standalone PCS
NACKs still have only two slot bits. Flushing replay history on a down
link prevents an old payload from being replayed after recovery. The
raw port cannot distinguish a delayed NACK after that slot is reused.
The service does not reinterpret arbitrary legacy VLIW pulses, and the
matrix service uses its own scheduled network. There is no unbounded
liveness claim for either interface.

## Checks

```sh
python3 -B uvm_tb/vcs/run.py nim_retirement pcs_recovery dragonfly_recovery --jobs 1 --out "$OUT"
bash formal/pcs_window/run.sh
```

The scoreboard predicts the grants, clocks, sequence and data faults,
feedback, credit occupancy, output visibility, payload, status, source,
tag and destination. Held results are checked every cycle. The checker
requires a drain tail to detect extra responses. A clean UVM summary
alone cannot bypass the count and timing checks.

| Seed and traffic | Accepted | OK | Retry limit | Interrupted | Retired | Max age |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 8870 mixed | 2048 | 1550 | 380 | 118 | 2048 | 1049 |
| 8871 hotspot | 2048 | 1545 | 390 | 113 | 2048 | 167 |
| 8872 rotating | 2048 | 1542 | 390 | 116 | 2048 | 1048 |
| 8875 clean timestamp wrap | 8192 | 8192 | 0 | 0 | 8192 | 533 |
| 8876 isolated failures | 2048 | 1920 | 128 | 0 | 2048 | 11995 |

The first three seeds exercise retraining with a pending retry and
during an output stall. The maximum observed bypass count was seven
eligible grants. Seed 8875 blocks the hotspot before the 16-bit wrap,
then forces a flight across the boundary. Seed 8876 blocks port 0 for
12000 clocks and corrupts every attempt on its first 128 requests.
All seven other streams finish before that sink resumes. The remaining
128 requests on port 0 then return normal data. Seeds 8873 and 8874
mutate the expected status and arrival mask and must fail in NIM_RETIRE
and NIM_ATTEMPT respectively.

The directed PCS test at seed 8822 reproduced stale slot 0 data after
retraining before the valid-bit fix. It now probes all four invalidated
slots and sends fresh data. The PCS SAT checks exercise 13 clocks with
a reachable collision witness and a separate arbitrary-state transition
for the selected replay slot. These proofs cover the PCS window only.
