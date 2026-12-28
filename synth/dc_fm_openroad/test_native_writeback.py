"""Negative controls on a copy of an actual writeback proof directory."""
from pathlib import Path
from shutil import copyfile
import sys
from native_bank_receipt import require
from native_writeback import audit


def test(original, scratch):
    reference = audit(original)
    scratch.mkdir()
    for name in list(reference["sha256"])+["outer.v", "proof.tcl"]:
        copyfile(original/name, scratch/name)
    require(audit(scratch) == reference, "copy differs")
    mutations = [
        ("cutpoints.rpt", "/matrix_words[0]", "/matrix_words[1]"),
        ("first_selection.rpt", " (MATCHED)", " (MISSING)"),
        ("final_selection.rpt", "Verify points: None", "Verify points: 10"),
        ("final_exclusions.rpt", "None", "matrix_words[0]"),
        ("passing.rpt", "  Impl ", "  Lost "),
        ("complete_status.rpt", " Passing compare points", " Missing compare points"),
    ]
    if reference.get("reclassified_zero_registers"):
        mutations.extend([
            ("first_passing.rpt", "  Ref  DFF0 ", "  Ref  DFF  "),
            ("complete_status.rpt", "5648", "5647"),
            ("complete_status.rpt", "Verification INCONCLUSIVE", "Verification SUCCEEDED"),
        ])
    for name, src, dst in mutations:
        path = scratch/name
        text = path.read_text()
        require(src in text, name)
        path.write_text(text.replace(src, dst, 1))
        try:
            audit(scratch)
        except ValueError:
            print("rejected", name)
        else:
            raise ValueError("missed "+name)
        path.write_text(text)


if __name__ == "__main__":
    test(Path(sys.argv[1]), Path(sys.argv[2]))
