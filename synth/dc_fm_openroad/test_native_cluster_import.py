"""Negative controls for the mapped cluster importer on real gate probes."""
from pathlib import Path
import sys
from native_bank_grt import require
from native_cluster_import import BUF, check


def negative_controls(root):
    tested = 0
    for top in ("ecc", "dma", "pcs0", "pcs1"):
        data = (root/(top+".v")).read_bytes()
        pins = check(data, top)
        matches = list(BUF.finditer(data))
        first, second = matches[:2]
        require(first[2] != second[2] and first[3] != second[3], "test pins")
        for label, replacement in (
            ("input", first[0].replace(first[2], second[2])),
            ("output", first[0].replace(first[3], second[3])),
            ("missing", b""),
            ("duplicate", first[0]*2),
            ("master", first[0].replace(b"BUFx2_", b"INVx1_")),
        ):
            changed = data.replace(first[0], replacement, 1)
            require(changed != data, "empty mutation")
            try:
                check(changed, top)
            except ValueError:
                tested += 1
            else:
                raise ValueError(f"missed {top} {label}")
        print(top, len(pins), "mappings, 5 controls rejected")
    print("NEGATIVE_CONTROLS", tested)


if __name__ == "__main__":
    negative_controls(Path(sys.argv[1]))
