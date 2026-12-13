"""Compare two VCS runs after removing only observed matrix writes."""
from pathlib import Path
import json
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from decode_steady.check import audit, require


def trace(path, reload):
    events = []
    writes = retired = 0
    loaded = False
    for line in path.read_text().splitlines():
        if line.startswith("RELOAD "):
            pos, total = map(int, re.fullmatch(r"RELOAD pos=(\d+) words=(\d+)", line).groups())
            require(reload and not loaded and pos == retired and 15 <= pos < 32,
                    "unexpected reload")
            require(total == writes + 131 * 128, "incomplete matrix")
            writes = total
            loaded = True
        elif line.startswith(("ADMIT ", "PREDICT ")):
            label, cycle = line.split(" cycle=")
            if line.startswith("ADMIT "):
                require(loaded == (reload and retired >= 15), "missing reload")
                loaded = False
            else:
                require(not loaded, "write after grant")
                retired += 1
            events.append((label, int(cycle) - writes))
    require(not loaded and retired == 32 and len(events) == 64, "incomplete history")
    return events, writes


def compare(work):
    runs = []
    for number in (1, 2):
        path = work / f"{number:02d}_batch_test_8940" / "sim.log"
        result = audit(work, 8940, 1, 32, path=path)
        events, words = trace(path, number == 2)
        counts = dict(result["counts"])
        cycles = counts.pop("cycles")
        if number == 1:
            baseline, traffic, reference_cycles = events, counts, cycles
        require(events == baseline, "prediction, admission or retirement differs")
        require(counts == traffic and cycles - words == reference_cycles, "traffic differs")
        # Inclusive from the cycle after prompt retirement, including all writes.
        interval = result["last"] - events[29][1]
        runs.append(dict(reload_words=words, feedback_cycles=interval,
                         tokens_per_mcycle=17e6/interval, total_cycles=cycles,
                         checks=counts["checks"], stalls=counts["stalls"]))
    require(runs[1]["feedback_cycles"] - runs[0]["feedback_cycles"] == 17*131*128,
            "wrong feedback interval")
    return dict(seed=8940, feedback_tokens=17, resident=runs[0], serial_reload=runs[1],
                rate_ratio=runs[1]["feedback_cycles"]/runs[0]["feedback_cycles"])


if __name__ == "__main__":
    work = Path(sys.argv[1])
    result = compare(work)
    (work / "pair.json").write_text(json.dumps(result, indent=2) + "\n")
    print("RESIDENCY_OK", result["rate_ratio"])
