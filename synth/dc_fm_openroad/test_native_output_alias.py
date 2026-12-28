"""Independently damage each type of exported output alias probe."""
from pathlib import Path
import sys
from native_bank_receipt import require
from native_output_alias import BUF, validate


def audit(root):
    count = 0
    probes = sorted(root.glob("alias_*.pins"))
    require(len(probes) == 9, "probe count")
    for path in probes:
        name = path.stem
        family = name[len("alias_"):-1]
        data = path.with_suffix(".v").read_bytes().split(b"module "+name.encode(), 1)[1]
        validate(data, family)
        m, n = list(BUF.finditer(data))[:2]
        for corrupt in [b"", m[0]*2, m[0].replace(b"BUFx2", b"INVx1"),
                        m[0].replace(m[3], n[3]), m[0].replace(b".A(", b".A(wrong_")]:
            try:
                validate(data.replace(m[0], corrupt, 1), family)
            except ValueError:
                count += 1
            else:
                raise ValueError("missed mutation "+name)
    print("REJECTED_OUTPUT_ALIASES", count)


if __name__ == "__main__":
    audit(Path(sys.argv[1]))
