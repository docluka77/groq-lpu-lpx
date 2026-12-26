"""Stage the two FWHT test inputs generated on a separate model host."""
import hashlib
import json
from pathlib import Path
import struct
import sys


def stage(src: Path, out: Path) -> None:
    expected = ("fwht_kv_vec.txt", "bench_meta.json", "receipt.log")
    payload = {name: (src / name).read_bytes() for name in expected}
    manifest = "".join(f"{hashlib.sha256(data).hexdigest()}  {name}\n"
                       for name, data in payload.items())
    if manifest != (src / "vectors.sha256").read_text():
        raise ValueError("FWHT vector input digest or file list mismatch")
    generator = hashlib.sha256(Path(__file__).with_name("prepare.py").read_bytes()).hexdigest()
    if not any(line.startswith(generator + "  ") and line.endswith("/prepare.py")
               for line in payload["receipt.log"].decode().splitlines()):
        raise ValueError("FWHT generator does not match this checkout")
    meta = json.loads(payload["bench_meta.json"])
    records = meta["records"]
    rows = payload["fwht_kv_vec.txt"].decode().splitlines()
    if meta["model"] != "qwen2.5-1.5b" or len(records) != 160 or len(rows) != len(records):
        raise ValueError("Expected 160 Qwen2.5-1.5B FWHT records")
    for i, (row, record) in enumerate(zip(rows, records)):
        control = [str(record[k]) for k in ("idx", "bypass", "qmode", "mxint8", "autoprom", "thresh")]
        words = [struct.pack(">f", x)[:2].hex() for x in record["ref"]]
        vectors = ["".join(reversed(words[j:j+8])) for j in (0, 8)]
        if i != record["idx"] or len(words) != 16 or row.split() != control + vectors:
            raise ValueError(f"FWHT stimulus differs from metadata at beat {i}")
    for name, data in payload.items():
        (out / name).write_bytes(data)
    (out / "vectors.sha256").write_text(manifest)
    print(f"STAGED FWHT inputs from {src}, 160 beats, generator {generator}", flush=True)


if __name__ == "__main__":
    stage(Path(sys.argv[1]), Path(sys.argv[2]))
