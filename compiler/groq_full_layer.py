"""Compile all five Stories260K blocks. No hidden states or reference outputs as input."""
import argparse
import hashlib
import json
import os
from pathlib import Path

import numpy as np
import sentencepiece as sp

if __package__:
    from .groq_deterministic_compiler import GroqVliwInstr, SLICE_ICU
    from .groq_linear_vliw import emit_linear
else:
    from groq_deterministic_compiler import GroqVliwInstr, SLICE_ICU
    from groq_linear_vliw import emit_linear

PROMPT = "Once upon a time, there was a little girl named Lily. She lived with her family."
ALT = "A small brown dog was looking for a friend in the forest when he saw a bird."
MODEL_SHA = "b0a507e7ad0f626624f17112325e66691f9076d622e1d3274d103d00299f2696"
TOKENIZER_SHA = "dfff07d929db979913f166ec94a6f5ecad4c70cfed8eb5c9cbe7e464455e46f5"

# Separate controller instruction space. Slice words are assembled in groq_linear_vliw.
BEGIN, EMBED, RMS, PACK, TILE, ROPE, SAVE_KV, SCORE, EXP, MIX, ADD, SWIGLU, OUTPUT = range(1, 14)
QKV, ATTN_OUT, GATE_UP, DOWN = range(4)


def compile_range(first, stop):
    """Absolute positions [first,stop). Nonzero first resumes on-chip history."""
    if not 0 <= first < stop <= 16:
        raise ValueError("require 0 <= first < stop <= 16")
    code = []
    layer = 0

    def issue(op, row=0, head=0, base=0, width=0, dst=0, block=0, chunk=0, stage=0):
        code.append(GroqVliwInstr(target_slice=SLICE_ICU, prec_mode=15, imm16=op,
                                  src_stream_a=row, src_stream_b=head, mem_base_addr=base,
                                  vec_length=width, dst_stream=dst, sxm_shift_amt=block,
                                  mem_stride=chunk, sync_mask=stage, trace_tag=layer))

    def rows(op, mark=0, **fields):
        for r in range(first, stop):
            issue(op, row=r, stage=mark if r == stop - 1 else 0, **fields)

    def projection(start, dst, blocks, chunks, mark):
        for part in range(chunks):
            for block in range(blocks):
                tile = start + part * blocks + block
                last = part + 1 == chunks and block + 1 == blocks
                issue(TILE, base=tile, dst=dst, block=block, chunk=part, stage=mark if last else 0)

    issue(BEGIN, row=first, width=stop)
    rows(EMBED)
    for layer in range(5):
        rows(RMS, 1, base=3128)
        rows(PACK, width=64)
        projection(0, QKV, 4, 1, 2)
        rows(ROPE, 3)
        rows(SAVE_KV, 4)
        for row in range(first, stop):
            for head in range(8):
                issue(SCORE, row, head)
                issue(EXP, row, head)
                issue(MIX, row, head, stage=5 if row == stop - 1 and head == 7 else 0)
        rows(PACK, width=64)
        projection(4, ATTN_OUT, 2, 1, 6)
        rows(ADD, 7, dst=ATTN_OUT)
        rows(RMS, 8, base=3144)
        rows(PACK, width=64)
        projection(6, GATE_UP, 11, 1, 9)
        rows(SWIGLU, 10)
        rows(PACK, width=172)
        projection(17, DOWN, 2, 3, 11)
        rows(ADD, 12, dst=DOWN)
    issue(OUTPUT)
    if len(code) > 4096:
        raise ValueError("controller instruction memory overflow")
    return code


def words(array, bits=32):
    mask = (1 << bits) - 1
    for row in array.reshape(-1, 128 // bits):
        yield "".join(f"{int(n) & mask:0{bits//4}x}" for n in reversed(row))


def parameters(path):
    # Parse native checkpoint order independently of the PyTorch reference.
    if hashlib.sha256(path.read_bytes()).hexdigest() != MODEL_SHA:
        raise ValueError("wrong Stories260K release")
    with path.open("rb") as f:
        if np.fromfile(f, "<i4", 7).tolist() != [64, 172, 5, 8, 4, 512, 512]:
            raise ValueError("wrong shape")

        def read(*dims):
            return np.fromfile(f, "<f4", int(np.prod(dims))).reshape(dims).astype(np.float64)

        embedding = read(512, 64)
        att, q, k, v, o = (read(5, *shape) for shape in [(64,), (64,64), (32,64), (32,64), (64,64)])
        ff, gate, down, up = read(5,64), read(5,172,64), read(5,64,172), read(5,172,64)
    angles = np.outer(np.arange(16), 10000.0 ** (-np.arange(4) / 4.0))
    rope = np.stack([np.cos(angles), np.sin(angles)], -1)
    for l in range(5):
        scales = []
        for w in (np.vstack([q[l], k[l], v[l]]), o[l], np.vstack([gate[l], up[l]]), down[l]):
            step = np.maximum(abs(w).max(1), 1e-12) / 127
            quant = np.rint(w / step[:, None])
            nc, nk = (-len(w)) % 32, (-w.shape[1]) % 64
            quant = np.pad(quant, ((0, nc), (0, nk)))
            scale = np.pad(np.rint(step * 2**24), (0, nc))
            for i in range(0, quant.shape[1], 64):
                for j in range(0, len(quant), 32):
                    tile = quant[j:j+32, i:i+64].reshape(2, 16, 4, 16)
                    yield from words(tile.transpose(0, 2, 3, 1), 8)
                    scales.append(scale[j:j+32])
        yield from words(np.stack(scales))
        yield from words(np.rint(att[l] * 4096))
        yield from words(np.rint(ff[l] * 4096))
        yield from words(np.rint(rope * 32768))
        yield from words(np.rint(65536 * np.exp(-np.arange(512) / 32)))
        sigmoid = np.rint(65536 / (1 + np.exp(-np.arange(-256, 257) / 32)))
        yield from words(np.pad(sigmoid, (0, 3)))
    yield from words(np.rint(embedding * 4096))


def compile_model(out, model, text):
    out.mkdir(exist_ok=True, parents=True)
    path = model / "tok512.model"
    if hashlib.sha256(path.read_bytes()).hexdigest() != TOKENIZER_SHA:
        raise ValueError("wrong tokenizer")
    tokenizer = sp.SentencePieceProcessor(model_file=str(path))
    tokens = [tokenizer.bos_id()] + tokenizer.encode(text)
    if len(tokens) < 16:
        raise ValueError("input must supply at least 16 tokens including BOS")
    (out / "tokens.hex").write_text("".join(f"{t:03x}\n" for t in tokens[:16]))
    cfg = list(parameters(model / "stories260K.bin"))
    if len(cfg) != 25437:
        raise ValueError("invalid configuration geometry")
    (out / "parameters.hex").write_text("\n".join(cfg) + "\n")
    emit_linear(out)
    sizes = {}
    for name, first, stop in (("full", 0, 16), ("prefix", 0, 15), ("append", 15, 16)):
        program = compile_range(first, stop)
        sizes[name] = len(program)
        (out / f"{name}.hex").write_text("".join(w.to_hex36() + "\n" for w in program))
    (out / "programs.json").write_text(json.dumps(sizes, indent=2) + "\n")
    print("controller words", sizes, "tokens", tokens[:16])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--model", type=Path, default=os.getenv("STORIES_MODEL"), required="STORIES_MODEL" not in os.environ)
    parser.add_argument("--text", default=PROMPT)
    args = parser.parse_args()
    compile_model(args.out, args.model, args.text)
