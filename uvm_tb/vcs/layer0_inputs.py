"""Export the exact projection rows used by the six Layer 0 fixtures.

Run with a model directory as the only argument. Stdout contains weights
and must stay in the experiment directory. No model is executed here.
"""
import base64
from hashlib import sha256
import json
import os
from pathlib import Path
import struct
import sys

# Model path, original width, output rows, tested K, first embedding row.
CASES = {
    "stories15M.bin": (288, 128, 288, 0),
    "stories110M.bin": (768, 64, 768, 0),
    "qwen2.5-0.5b": (896, 64, 896, 100),
    "qwen2.5-1.5b": (1536, 64, 1024, 100),
    "qwen2.5-3b": (2048, 64, 2048, 200),
    "qwen2.5-7b": (3584, 64, 3584, 200),
}
Q_PROJ = "model.layers.0.self_attn.q_proj.weight"
EMBED = "model.embed_tokens.weight"


def regular(directory, name):
    if name != Path(name).name:
        raise ValueError("Expected a file name")
    path = directory / name
    if path.resolve(strict=True) != path or not path.is_file():
        raise ValueError("Unexpected model file path")
    return path


def read_rows(f, offset, rows, width, cols, size):
    if offset < 0 or not 0 < cols <= width:
        raise ValueError("Invalid tensor slice")
    f.seek(offset)
    block = f.read(rows * width * size)
    if len(block) != rows * width * size:
        raise ValueError("Truncated tensor")
    return b"".join(block[j*width*size:(j*width+cols)*size] for j in range(rows))


def qwen_rows(directory, key, first, rows, width, cols):
    # Narrow reader for the original uncompressed BF16 checkpoints. Validate
    # offsets against the tensor dimensions and physical file before slicing.
    idx = directory / "model.safetensors.index.json"
    name = "model.safetensors"
    if idx.exists():
        name = json.loads(regular(directory, idx.name).read_text())["weight_map"][key]
    with regular(directory, name).open("rb") as f:
        n = struct.unpack("<Q", f.read(8))[0]
        if not 0 < n <= 16 * 1024 * 1024:
            raise ValueError("Invalid header length")
        desc = json.loads(f.read(n))[key]
        height, stride = desc["shape"]
        start, end = desc["data_offsets"]
        if (desc["dtype"] != "BF16" or stride != width or height < first+rows or
                (key == Q_PROJ and height != width) or start < 0 or
                end-start != height*width*2 or 8+n+end > f.seek(0, 2)):
            raise ValueError("Unexpected BF16 shape or data bounds")
        return read_rows(f, 8+n+start+2*first*width, rows, width, cols, 2)


def payload(directory, name):
    width, rows, cols, first = CASES[name]
    if name.endswith(".bin"):
        with regular(directory, name).open("rb") as f:
            dim, _, layers, _, _, vocab, _ = struct.unpack("<7i", f.read(28))
            if dim != width or layers != {288: 6, 768: 12}[width] or abs(vocab) != 32000:
                raise ValueError("Unexpected Stories model header")
            w = read_rows(f, 28+4*(abs(vocab)+layers)*dim, rows, width, cols, 4)
            a = read_rows(f, 28+4*first*dim, 4, width, cols, 4)
    else:
        model = directory / name
        if model.resolve(strict=True) != model:
            raise ValueError("Unexpected checkpoint directory")
        w = qwen_rows(model, Q_PROJ, 0, rows, width, cols)
        a = qwen_rows(model, EMBED, first, 4, width, cols)
    return w + a


def encode(directory):
    report = {}
    for name in CASES:
        raw = payload(directory, name)
        report[name] = dict(layout=list(CASES[name]), sha256=sha256(raw).hexdigest(),
                            data=base64.b64encode(raw).decode("ascii"))
    return json.dumps(report, sort_keys=True, separators=(",", ":")) + "\n"


def unpack(path, name, expected_sha256):
    import numpy as np
    if path.stat().st_size > 4*1024*1024:
        raise ValueError("Oversized projection input")
    content = path.read_bytes()
    if sha256(content).hexdigest() != expected_sha256:
        raise ValueError("Projection input digest mismatch")
    cases = json.loads(content)
    if set(cases) != set(CASES):
        raise ValueError("Projection model list mismatch")
    entry = cases[name]
    raw = base64.b64decode(entry["data"], validate=True)
    width, rows, cols, first = CASES[name]
    dtype = "<f4" if name.endswith(".bin") else "<u2"
    if (entry["layout"] != [width, rows, cols, first] or
            sha256(raw).hexdigest() != entry["sha256"] or
            len(raw) != (rows+4)*cols*np.dtype(dtype).itemsize):
        raise ValueError("Projection layout or payload mismatch")
    values = np.frombuffer(raw, dtype=dtype).reshape((rows+4, cols))
    if dtype == "<u2":
        values = (values.astype("<u4") << 16).view("<f4")
    if not np.isfinite(values).all():
        raise ValueError("Nonfinite projection values")
    return values[:rows], values[rows:], (width, width)


def configured_inputs(name):
    path = os.environ.get("GROQ_L0_INPUTS")
    digest = os.environ.get("GROQ_L0_SHA256")
    if path is None and digest is None:
        return None
    if not path or not digest:
        raise ValueError("Set GROQ_L0_INPUTS and GROQ_L0_SHA256 together")
    return unpack(Path(path), name, digest)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: layer0_inputs.py MODEL_DIRECTORY > ARCHIVE.json")
    sys.stdout.write(encode(Path(sys.argv[1]).resolve(strict=True)))
