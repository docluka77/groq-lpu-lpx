"""Require the independent QKV monitor to catch a flipped weight sign bit."""
from pathlib import Path
import re
import shutil
import subprocess
import sys


def main(build, out):
    build = build.resolve(strict=True)
    out = out.resolve()
    out.mkdir()
    for name in ("ref0.hex", "ref1.hex"):
        shutil.copyfile(build/name, out/name)
    lines = (build/"image.hex").read_text().splitlines()
    lines[0] = f"{int(lines[0], 16) ^ 0x80:032x}"
    (out/"image.hex").write_text("\n".join(lines)+"\n")
    with (out/"sim.log").open("w") as log:
        subprocess.run([str(build/"simv"), "+UVM_TESTNAME=batch_test", "+ntb_random_seed=8924",
                        "+UVM_VERBOSITY=UVM_LOW", f"+DIR={out}", "+COUNT=2", "+CLEAN"],
                       cwd=out, timeout=900, stdout=log, stderr=subprocess.STDOUT)
    text = (out/"sim.log").read_text()
    errors = re.findall(r"^UVM_(?:ERROR|FATAL) .*\[([^\]]+)\] (.*)$", text, re.M)
    if (len(errors) != 1 or errors[0][0] != "BATCH_BITS" or
            not re.search(r"p=\s*0 stage=\s*2 j=\s*0 ", errors[0][1]) or
            "[NEW_UVM_PASS]" in text or "PREDICT user=" in text):
        raise ValueError(f"unexpected mutation outcome {errors}")
    print("EXPECTED_FAIL", *errors[0])


if __name__ == "__main__":
    main(*map(Path, sys.argv[1:]))
