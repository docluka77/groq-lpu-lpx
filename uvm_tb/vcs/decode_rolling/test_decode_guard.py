"""In-memory controls for the barrier and rolling decode log readers."""
from contextlib import nullcontext
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from decode_steady.check import aligned_window, audit, read_events
from decode_rolling.check import run


class Vectors:
    """Each synthetic lane always predicts its own ID, even after step 15."""
    def __truediv__(self, name):
        u = int(name[3:-4])
        widths = (64, 128, 128, 64, 64, 64, 344, 172, 64) * 5 + (64,)
        scores = f"{1 << (32*u):0256x} {u}"
        record = [str(u)] + ["0 " * n for n in widths] + [scores] + ["0" * 256 + f" {u}"] * 15
        return self.File(record * 32)

    class File:
        def __init__(self, lines):
            self.lines = lines

        def open(self):
            return nullcontext(iter(self.lines))


class Log:
    def __init__(self, lines):
        self.lines = lines

    def read_text(self):
        return "\n".join(self.lines)


def trace(rolling, swap=False, split_idle=False):
    width, steps = (16, 4 if swap else 32) if rolling else (1, 16)
    rows = [f"USER u={u} quota={steps if u < width else 0} first=28526" for u in range(16)]
    t = 28526
    for k in range(steps):
        mask = (1 << width) - 1
        if k and split_idle:
            rows.append(f"ADMIT mask=00ff cycle={t}")
            t += 1
            mask = 0xff00
        elif k and rolling:
            mask = 0x8000  # user 15 joins the 15 queued users on launch
        elif k == 15:
            t += 16768  # first matrix reload after prompt retirement
        rows.append(f"ADMIT mask={mask:04x} cycle={t}")
        if rolling:
            rows.append(f"BATCH mask=ffff cycle={t}")
        t += 100
        for u in range(width):
            if rolling and not split_idle and u and k + 1 < steps:
                rows.append(f"ADMIT mask={1 << (u-1):04x} cycle={t}")
            split, alt = 1 + u % 3, (u + 7) % 16
            pos, ref = (k - split, alt) if swap and k >= split else (k, u)
            rows.append(f"PREDICT user={u} pos={pos} id={ref} cycle={t}")
            if swap and k + 1 == split:
                rows.append(f"REPLACE user={u} ref={alt} cycle={t}")
            t += 1
    if rolling:
        count = 8 if split_idle else 16
        rows.append(f"ROLL prefetched={count*(steps-1)} replacements={16 if swap else 0}")
    n = width * steps
    rows.extend(["UVM_ERROR : 0", "UVM_FATAL : 0",
                 f"UVM_INFO guard [NEW_UVM_PASS] requests={n} retired={n} batches={steps} "
                 f"singles={steps if width == 1 else 0} checks={5524*n} tiles={131*steps} "
                 f"transfers={3144*n} overlap={2080*steps} replay={1048*steps if swap else 0} "
                 f"local_writes={1048*(16*steps+n)} cycles={t+39}"])
    return rows


class GuardTests(unittest.TestCase):
    def test_windows(self):
        fixed = run(Vectors(), 8941, Log(trace(True)))
        self.assertEqual(fixed["feedback_tokens"], 272)
        self.assertEqual(fixed["decode_cycles"] - fixed["aligned_cycles"], 15)
        result = audit(Vectors(), 8940, 1, 16, path=Log(trace(False)))
        self.assertEqual((result["decode_cycles"], result["aligned_cycles"]), (101, 16869))
        with self.assertRaisesRegex(ValueError, "overlapping"):
            aligned_window([list(range(16)), list(range(5, 21))])

    def test_barrier_mutations(self):
        rows = trace(False)
        bad = rows[:18] + ["REPLACE user=0 ref=0 cycle=28626"] + rows[18:]
        for case in (bad, rows[:-1] + [rows[-1].replace("singles=16", "singles=0")]):
            with self.assertRaises(ValueError):
                audit(Vectors(), 8940, 1, 16, path=Log(case))

    def test_overlap(self):
        result = run(Vectors(), 8951, Log(trace(True, True)))
        self.assertEqual((result["admitted_while_live"], result["joined_at_launch"],
                          result["queued_before_drain"], result["replacements"]), (45, 3, 48, 16))
        # The split-idle mutation first misses the lane grant deadline.
        with self.assertRaisesRegex(ValueError, "late admission"):
            run(Vectors(), 8951, Log(trace(True, True, True)))
        rows = trace(True, True)
        rows[17] = "BATCH mask=ffff cycle=28527"
        with self.assertRaisesRegex(ValueError, "missed batch launch"):
            run(Vectors(), 8951, Log(rows))

    def test_delayed_grant(self):
        rows = trace(True, True)
        # Join user 0 to user 1's grant one cycle late after replacement.
        # All cohort masks, launch times, retirements and totals stay intact.
        rows.remove("ADMIT mask=0001 cycle=28627")
        idx = rows.index("ADMIT mask=0002 cycle=28628")
        rows[idx] = "ADMIT mask=0003 cycle=28628"
        with self.assertRaisesRegex(ValueError, "late admission user=0 cycle=28628"):
            run(Vectors(), 8951, Log(rows))

    def test_rolling_pause_limits(self):
        # User 3 pauses after its first retirement. Nothing is queued
        # when this cohort drains, so a later singleton is legitimate.
        quota = [1, 1, 1, 2]
        rows = [f"USER u={u} quota={quota[u] if u < 4 else 0} first=28526" for u in range(16)]
        rows += ["ADMIT mask=000f cycle=28526", "BATCH mask=000f cycle=28526"]
        rows += [f"PREDICT user={u} pos=0 id={u} cycle={30000+u}" for u in range(4)]

        def replay(delay):
            t = 30003 + delay
            events = rows.copy()
            events += [f"ADMIT mask=0008 cycle={t}", f"BATCH mask=0008 cycle={t}",
                       f"PREDICT user=3 pos=1 id=3 cycle={t+100}"]
            return read_events("\n".join(events), quota, True, rolling=True)

        delayed = rows[:16] + ["ADMIT mask=0001 cycle=28526", "ADMIT mask=000e cycle=28527"]
        with self.assertRaisesRegex(ValueError, "late admission user=1"):
            read_events("\n".join(delayed), quota, True, rolling=True)
        for delay in (40000, 62000):
            replay(delay)
        with self.assertRaisesRegex(ValueError, "early admission"):
            replay(39999)
        with self.assertRaisesRegex(ValueError, "late admission user=3"):
            replay(62001)

    def test_rolling_mutations(self):
        rows = trace(True, True)
        for index, old, new in [
            (0, "quota=4", "quota=5"), (17, "28526", "28527"),
            (19, "ref=7", "ref=6"), (19, "28626", "28627"),
            (-4, "prefetched=48", "prefetched=45"), (-4, "replacements=16", "replacements=0"),
        ]:
            changed = rows.copy()
            changed[index] = rows[index].replace(old, new)
            self.assertNotEqual(changed, rows)
            with self.subTest(index=index, old=old), self.assertRaises(ValueError):
                run(Vectors(), 8951, Log(changed))
        # Final cohort has no queued next request. Its last two users cannot retire together.
        changed = rows.copy()
        changed[-6] = rows[-6].split("cycle=")[0] + "cycle=" + rows[-5].split("cycle=")[1]
        with self.assertRaisesRegex(ValueError, "duplicate"):
            run(Vectors(), 8951, Log(changed))

    def test_variable_pause(self):
        rows = trace(True, True)[:16] + ["PREDICT user=3 pos=0 id=3 cycle=30000",
                                      "ADMIT mask=0008 cycle=30001"]
        with self.assertRaisesRegex(ValueError, "early admission"):
            read_events("\n".join(rows), [4]*16, True)


if __name__ == "__main__":
    unittest.main()
