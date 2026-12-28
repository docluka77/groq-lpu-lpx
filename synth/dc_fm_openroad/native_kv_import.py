"""Materialize the ECC input/output alias for the hierarchical KV import.

The Yosys gates contain a direct data_in to codeword_out feedthrough.
Check its exact context and retain the unmodified extraction for comparison.
"""
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from native_bank_grt import mapped_sram_count, require

CELL = "BUFx2_ASAP7_75t_R"
ALIAS = "  assign codeword_out[63:0] = data_in;\n"
PREFIX = "kv_ecc_feed_"


def restore(data):
    # Independent inverse. Only accept a one-to-one, ordered identity.
    regex = (r"^  "+CELL+" "+PREFIX+r"(\d+) \(\n    \.A\(data_in\[(\d+)\]\),\n"
             r"    \.Y\(codeword_out\[(\d+)\]\)\n  \);\n")
    matches = list(re.finditer(regex, data, re.M))
    expected = [(str(i),)*3 for i in range(64)]
    require([m.groups() for m in matches] == expected, "invalid SECDED feedthrough")
    require(all(a.end() == b.start() for a, b in zip(matches, matches[1:])), "noncontiguous rewrite")
    return data[:matches[0].start()]+ALIAS+data[matches[-1].end():]


def prepare(root):
    design = root/"groq_native_kv_mapped.v"
    source = design.read_bytes()
    sha = sha256(source).hexdigest()
    info = json.loads((root/"extraction.json").read_text())
    require(sha == info["sha256"] and info["macros"] == 64, "mismatched extraction")
    text = source.decode()
    ecc, = re.findall(r"^module (\\groq_sram_ecc_secded\$\S+) \(", text, re.M)
    body = text.split("module "+ecc+" (")[1].split("endmodule")[0]
    require(text.count(ALIAS) == body.count(ALIAS) == 1 and PREFIX not in text, "unexpected alias")
    require("  input [63:0] data_in;" in body and "  output [71:0] codeword_out;" in body, "ECC widths")
    require(text.count("  "+ecc+"  ") == 2, "SECDED instances per stripe")
    for i in range(4):
        require(text.count(f".stream_in_data(data_i[{128*i+127}:{128*i}])") == 1, "stripe binding")
    wires = "".join(f"  {CELL} {PREFIX}{i} (\n    .A(data_in[{i}]),\n"
                    f"    .Y(codeword_out[{i}])\n  );\n" for i in range(64))
    mapped = text.replace(ALIAS, wires)
    require(restore(mapped).encode() == source, "unexpected changes")
    with (root/"kv_extracted.v").open("xb") as keep:
        keep.write(source)
    design.write_text(mapped)
    require(mapped_sram_count(design, "groq_native_kv") == 64, "SRAM loss")
    digest = sha256(design.read_bytes()).hexdigest()
    (root/"feedthrough.json").write_text(json.dumps(dict(
        input_sha256=sha, output_sha256=digest, cell=CELL, bits_per_word=64,
        expanded_buffers=512, original_standard_cells=info["standard_cells"],
        standard_cells=info["standard_cells"]+512), indent=2)+"\n")
    (root/"copied.sha256").write_text(f"{sha}  kv_extracted.v\n{digest}  {design.name}\n")


if __name__ == "__main__":
    prepare(Path(sys.argv[1]))
