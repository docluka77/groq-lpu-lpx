"""Add one non-inverting driver per four-load matrix instruction control."""
from pathlib import Path
import json
import re
import sys

from native_bank_grt import require, file_hash


def isolate(root):
    path = root/"groq_native_kernel_mapped.v"
    data = path.read_text()
    meta = root/"extraction.json"
    info = json.loads(meta.read_text())
    require(info["standard_cells"] == 0 and info["macros"] == 4
            and info["sha256"] == file_hash(path), "kernel extraction")
    ports = {"addr_in": ("addr_i", 11), "ce_in": ("en_i", 1), "we_in": ("we_i", 1)}
    cells = []
    buffered = data
    changes = []
    for pin, (port, width) in ports.items():
        net = "drive_"+port
        old, new = f".{pin}({port})", f".{pin}({net})"
        require(net not in data and data.count(old) == 4, port)
        buffered = buffered.replace(old, new)
        changes.append((old, new))
        cells.append("  wire "+(f"[{width-1}:0] " if width>1 else "")+net+";")
        for i in range(width):
            sel = f"[{i}]" if width>1 else ""
            cells.append(f"  BUFx8_ASAP7_75t_R port_{port}_{i} (.A({port}{sel}), .Y({net}{sel}));")
    header = "  fakeram7_2048x39 "
    patch = "\n".join(cells)+"\n"
    require(data.count(header) == 4 and "port_addr_i_" not in data, "kernel format")
    buffered = buffered.replace(header, patch+header, 1)
    restored = buffered.replace(patch, "", 1)
    for old, new in changes:
        restored = restored.replace(new, old)
    require(restored == data and buffered.count("  BUFx8_ASAP7_75t_R ") == 13, "unexpected buffer edit")
    (root/"unbuffered.v").write_text(data)
    path.write_text(buffered)
    info.update(raw_sha256=info["sha256"], sha256=file_hash(path), standard_cells=13, port_buffers=13)
    meta.write_text(json.dumps(info, indent=2)+"\n")
    (root/"copied.sha256").write_text(f"{info['sha256']}  {path.name}\n{info['raw_sha256']}  unbuffered.v\n")


if __name__ == "__main__":
    isolate(Path(sys.argv[1]))
