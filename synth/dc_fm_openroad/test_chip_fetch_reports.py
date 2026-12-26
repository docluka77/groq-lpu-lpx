"""Exercise registered-fetch report checks on a private copy of a completed run."""
import argparse
from pathlib import Path
import shutil
import tempfile

from compare_chip_map_sta import read_run


def run(source):
    read_run(source)
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        for f in source.iterdir():
            if f.suffix in (".json", ".log", ".tcl", ".rpt", ".sdc", ".sha256") and f.is_file():
                shutil.copyfile(f, folder / f.name)
        if "fetch" not in read_run(folder)[1]:
            raise ValueError("Expected registered fetch data")

        def require_failure(name, corrupt):
            path = folder / name
            original = path.read_text()
            changed = corrupt(original)
            if not changed or changed == original:
                raise RuntimeError(f"Invalid negative control for {name}")
            path.write_text(changed)
            try:
                read_run(folder)
            except ValueError as error:
                print(f"Rejected {name}: {error}")
            else:
                raise RuntimeError(f"Missed corruption in {name}")
            finally:
                path.write_text(original)

        def truncate(text):
            return "\n".join(text.strip().splitlines()[:-1]) + "\n"

        require_failure("tt_pc_product.rpt", lambda s: "Warning\n" + s)
        require_failure("ss_pc_apb.rpt", lambda s: "Startpoint: unexpected\n")
        require_failure("tt_row_apb_bits.rpt", truncate)
        require_failure("ss_row_apb.rpt", lambda s: s.replace("(ideal)", "(propagated)"))
        require_failure("tt_max_rows.rpt", truncate)
        require_failure("ss_min_rows.rpt", truncate)
        require_failure("tt_row_products.rpt", truncate)
        require_failure("ss_row_product.rpt", lambda s: s.replace("Startpoint: ", "Startpoint: wrong "))
        require_failure("tt_telemetry.rpt", lambda s: s.replace("slack (", "missing ("))
        require_failure("fetch.json", lambda s: s.replace('"pc_bits": []', '"pc_bits": [101]', 1))
        require_failure("fetch.json", lambda s: s.replace('"mapped_sha256": "', '"mapped_sha256": "bad'))
        read_run(folder)
        print("FETCH_NEGATIVE_PASS")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("source", type=Path)
    run(ap.parse_args().source)
