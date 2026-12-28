"""Corrupt copies only. The binding checks can run before verification finishes."""
import argparse
from pathlib import Path
from shutil import copyfile

from native_arithmetic import audit, bindings
from native_bank_receipt import require


def test(original, scratch, base):
    scratch.mkdir()
    if base:
        reference = audit(original, base)
        names = reference["sha256"]
    else:
        names = ["fm.log", "ops.names", "proof.tcl", "arith_pins.rpt", "outer.v", "cutpoints.rpt"]
    for name in names:
        copyfile(original/name, scratch/name)

    def run():
        if base:
            return audit(scratch, base)
        return bindings(scratch, (scratch/"fm.log").read_text())

    clean = run()
    if base:
        require(clean == reference, "copy differs")
    a, b = (scratch/"arith_pins.rpt").read_text().splitlines()[:2]
    r0, i0 = a.split()[-2:]
    r1, i1 = b.split()[-2:]
    changes = [
        ("ops.names", "PRODUCT PRODUCT 0", "PRODUCT PRODUCT 1"),
        ("arith_pins.rpt", a+"\n", ""),
        ("arith_pins.rpt", i0, i1),
        ("arith_pins.rpt", r0, r1),
        ("cutpoints.rpt", "/matrix_words[0]", "/matrix_words[1]"),
        ("cutpoints.rpt", r0, r1),
        ("fm.log", "\t"+r0+"\n\t"+i0, "\t"+r0+"\n\t"+i1),
        ("proof.tcl", "set ok [verify]", "set ok 1"),
    ]
    if base:
        changes.extend([
            ("final_selection.rpt", "Verify points: None", "Verify points: 1"),
            ("final_exclusions.rpt", "None", "matrix_words[0]"),
            ("passing.rpt", "  Impl ", "  Lost "),
            ("complete_status.rpt", " Passing compare points", " Missing compare points"),
            ("after.rpt", "No unmatched points.", "1 unmatched point."),
        ])
        name, = [f for f in ["passing.rpt", "aborted.rpt", "remaining.rpt", "failing.rpt"]
                 if r0+"\n" in (scratch/f).read_text()]
        changes.append((name, i0+"\n", i1+"\n"))
    for name, src, dst in changes:
        path = scratch/name
        text = path.read_text()
        require(src in text, name+" lacks "+src)
        path.write_text(text.replace(src, dst, 1))
        try:
            run()
        except ValueError:
            print("rejected", name)
        else:
            raise ValueError("missed "+name)
        finally:
            path.write_text(text)
    require(run() == clean, "failed to restore copy")
    print("REJECTED", len(changes))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("original", type=Path)
    cli.add_argument("scratch", type=Path)
    cli.add_argument("--base", type=Path)
    args = cli.parse_args()
    test(args.original, args.scratch, args.base)
