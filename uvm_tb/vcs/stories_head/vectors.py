"""Independent CPU teacher and exact integer oracle for the tied Stories260K head."""
from hashlib import sha256
import json
import math
import os
from pathlib import Path
import sys

import numpy as np
import sentencepiece as sp
import torch

torch.set_num_threads(1)
torch.set_num_interop_threads(1)


def read_assets(path):
    model, tok = path / "stories260K.bin", path / "tok512.model"
    if sha256(model.read_bytes()).hexdigest() != "b0a507e7ad0f626624f17112325e66691f9076d622e1d3274d103d00299f2696":
        raise ValueError("unexpected Stories260K checkpoint")
    if sha256(tok.read_bytes()).hexdigest() != "dfff07d929db979913f166ec94a6f5ecad4c70cfed8eb5c9cbe7e464455e46f5":
        raise ValueError("unexpected tokenizer")
    with model.open("rb") as f:
        assert np.fromfile(f, "<i4", 7).tolist() == [64, 172, 5, 8, 4, 512, 512]

        def take(*shape):
            return torch.from_numpy(np.fromfile(f, "<f4", math.prod(shape)).reshape(shape))

        weights = dict(emb=take(512,64), att=take(5,64), q=take(5,64,64), k=take(5,32,64),
                       v=take(5,32,64), o=take(5,64,64), ff=take(5,64), gate=take(5,172,64),
                       down=take(5,64,172), up=take(5,172,64), norm=take(64))
    return weights, sp.SentencePieceProcessor(model_file=str(tok))


def prefill(w, tokens):
    # Batched causal FP32 teacher. No device values are used as a reference.
    def rms(x, scale):
        return x * torch.rsqrt(x.square().mean(-1, keepdim=True) + 1e-5) * scale

    n = len(tokens)
    angle = torch.outer(torch.arange(n).float(), 10000.0 ** (-torch.arange(4)/4.0))
    phase = torch.polar(torch.ones_like(angle), angle)[:,None,:]

    def rotate(a):
        z = torch.view_as_complex(a.contiguous().reshape(n, -1, 4, 2))
        return torch.view_as_real(z*phase).flatten(-2)

    x = w["emb"][tokens]
    for layer in range(5):
        y = rms(x, w["att"][layer])
        q, k, v = (y @ w[key][layer].T for key in ("q","k","v"))
        q, k = rotate(q), rotate(k).repeat_interleave(2, dim=1)
        v = v.reshape(n,4,8).repeat_interleave(2,dim=1)
        scores = torch.einsum("thd,shd->hts",q,k)/math.sqrt(8)
        probs = scores.masked_fill(torch.ones(n,n,dtype=torch.bool).triu(1),-torch.inf).softmax(-1)
        x = x + torch.einsum("hts,shd->thd",probs,v).reshape(n,64) @ w["o"][layer].T
        y = rms(x,w["ff"][layer])
        act = torch.nn.functional.silu(y @ w["gate"][layer].T) * (y @ w["up"][layer].T)
        x = x + act @ w["down"][layer].T
    return rms(x,w["norm"])


def pack(a, bits):
    return "".join(f"{int(x) & ((1<<bits)-1):0{bits//4}x}" for x in reversed(a))


def generate(out):
    model, tok = read_assets(Path(os.environ["STORIES_MODEL"]))
    prompt = "Once upon a time, there was a little girl named Lily. She lived with her family in a small house."
    tokens = ([tok.bos_id()] + tok.encode(prompt))[:16]
    assert len(tokens)==16
    hidden = prefill(model,tokens)
    emit(out,model,hidden,tokens)


def emit(out,model,hidden,tokens):
    weight = model["emb"]
    fp = hidden @ weight.T
    dx, dw = hidden.abs().amax(1,keepdim=True)/127, weight.abs().max()/127
    x = torch.round(hidden/dx).to(torch.int32).numpy()
    w = torch.round(weight/dw).to(torch.int32).numpy()
    # The reference logits are monolithic 64-wide signed dot products.
    ref = x.astype(np.int64) @ w.astype(np.int64).T
    pred = torch.from_numpy(ref).float()*dx*dw
    report = dict(tokens=tokens, fp_top=fp.argmax(1).tolist(), int_top=ref.argmax(1).tolist(),
                  top_matches=int((fp.argmax(1).numpy()==ref.argmax(1)).sum()),
                  mean_abs=float((fp-pred).abs().mean()), max_abs=float((fp-pred).abs().max()),
                  weight_step=dw.item(), activation_steps=dx.flatten().tolist())
    (out/"teacher.json").write_text(json.dumps(report,indent=2)+"\n")
    with (out/"head.hex").open("w") as file:
        for tile in range(16):
            for chip in range(8):
                k = 16*(chip%4)
                col = 32*tile+16*(chip//4)
                block = w[col:col+16,k:k+16].T
                inputs = x[:,k:k+16]
                for row in np.vstack([block,inputs]):
                    print(pack(row,8),file=file)
                for partial in inputs @ block:
                    for plane in range(3):
                        print(pack(partial >> (8*plane),8),file=file)
            for logits in ref:
                stop = 32*(tile+1)
                print(pack(logits[stop-32:stop],32),logits[:stop].argmax(),file=file)
    print("CPU teacher",report["top_matches"],"/16",report["mean_abs"],report["max_abs"],flush=True)
    return report


if __name__ == "__main__":
    generate(Path(sys.argv[1]))
