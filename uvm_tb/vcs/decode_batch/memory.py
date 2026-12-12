"""Check storage inferred in the controller without expanding the chip array."""
import json
from pathlib import Path
import subprocess
import sys


def main(out):
    out.mkdir()
    rtl = Path(__file__).resolve().parents[3] / "rtl"
    interfaces = []
    for module in ("groq_story_decode", "groq_matvec_cluster", "groq_head_reduce"):
        src = (rtl / (module+".sv")).read_text()
        start = src.index("module "+module)
        interfaces.append("(* blackbox *) "+src[start:src.index(");", start)+2]+"\nendmodule\n")
    (out/"ports.sv").write_text("".join(interfaces))
    (out/"batch.sv").write_bytes((rtl/"groq_decode_batch.sv").read_bytes())
    with (out/"synthesis.log").open("w") as log:
        subprocess.run(["yosys", "-m", "slang", "-p",
                        "read_slang --top groq_decode_batch ports.sv batch.sv; "
                        "hierarchy -check -top groq_decode_batch; proc; opt; memory -nomap; "
                        "check -assert; write_json design.json"], cwd=out, stdout=log,
                       stderr=subprocess.STDOUT, check=True)
    top = json.loads((out/"design.json").read_text())["modules"]["groq_decode_batch"]
    fields = ("WIDTH", "SIZE", "RD_PORTS", "WR_PORTS", "RD_CLK_ENABLE", "WR_CLK_ENABLE")
    arrays = {n: [int(c["parameters"][k], 2) for k in fields]
              for n, c in top["cells"].items() if c["type"] == "$mem_v2"}
    print(json.dumps(dict(fields=fields, arrays=arrays), indent=2))
    if len(arrays) != 8 or any(v != [128, 2096, 1, 1, 0, 1] for v in arrays.values()):
        raise ValueError("unexpected resident bank inference")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
