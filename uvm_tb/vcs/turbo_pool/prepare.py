#!/usr/bin/env python3
"""Generate 1..64 real Stories260K fixed-point user streams for turbo_pool verification."""
import os
from pathlib import Path
import sys
import numpy as np
import torch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stories_layer.reference import fixed, norm, program, quant, linear, rnd, expo, sig, emit_words
from stories_head.vectors import read_assets, pack


def load_prompts(model_dir: Path, n_users: int):
    base = [
        "Once upon a time, there was a little girl named Lily who lived in a small house.",
        "One day a boy called Tom went to the park with his little dog and a ball.",
    ]
    names = "Alice Ben Cat Daisy Emma Fox George Henry Iris Jane King Leo Max Nell".split()
    base += [f"{nm} ran into the forest and saw a tall tree beside the little house at the end of the road." for nm in names]
    if n_users <= len(base):
        return base[:n_users]
    # Extract additional distinct real stories from TinyStories-valid.txt
    valid_txt = model_dir / "TinyStories-valid.txt"
    extra = []
    if valid_txt.is_file():
        cur = []
        with valid_txt.open("r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                s = line.strip()
                if s == "<|endoftext|>":
                    text = " ".join(cur).strip()
                    if len(text) >= 60 and text not in base and text not in extra:
                        extra.append(text[:160])
                        if len(base) + len(extra) >= n_users:
                            break
                    cur = []
                elif s:
                    cur.append(s)
    while len(base) + len(extra) < n_users:
        idx = len(extra)
        extra.append(f"One sunny morning child {idx} found a bright red toy boat floating gently near the blue pond.")
    return (base + extra)[:n_users]


def main() -> None:
    out = Path(sys.argv[1])
    n_users = int(sys.argv[sys.argv.index("--users") + 1]) if "--users" in sys.argv else 16
    steps = int(sys.argv[sys.argv.index("--steps") + 1]) if "--steps" in sys.argv else 32
    model_dir = Path(os.environ["STORIES_MODEL"])
    m, tok = read_assets(model_dir)
    params = []
    theta = np.arange(512)[:, None] * 10000.0 ** (-np.arange(4)[None, :] / 4)
    table = np.rint(np.stack((np.cos(theta), np.sin(theta)), axis=-1) * 32768).astype(np.int64)
    emb = fixed(m["emb"])
    w = m["emb"].double().numpy()
    head = np.rint(w * 127 / np.abs(w).max()).astype(np.int64)

    with (out / "image.hex").open("w") as f:
        for l in range(5):
            d = dict(
                qkv=quant(torch.cat([m[k][l] for k in ("q", "k", "v")])),
                o=quant(m["o"][l]),
                ff=quant(torch.cat([m[k][l] for k in ("gate", "up")])),
                down=quant(m["down"][l]),
            )
            params.append(d)
            path = out / f"layer{l}.hex"
            program(path, d, fixed(m["att"][l]), fixed(m["ff"][l]))
            f.write(path.read_text())
        for c in range(0, 512, 32):
            for s in range(8):
                i, j = 16 * (s % 4), c + 16 * (s // 4)
                for row in head[j : j + 16, i : i + 16].T:
                    print(pack(row, 8), file=f)
        emit_words(f, fixed(m["norm"]))
        emit_words(f, emb)
        emit_words(f, table)
    assert len((out / "image.hex").read_text().splitlines()) == 28525

    prompts = load_prompts(model_dir, n_users)
    for user, text in enumerate(prompts):
        ids = ([tok.bos_id()] + tok.encode(text))[:15]
        while len(ids) < 15:
            ids.append(tok.bos_id())
        cache = [[] for _ in range(5)]
        with (out / f"ref{user}.hex").open("w") as f:
            def check(v):
                assert np.abs(v).max() < 2**31
                print(" ".join(f"{int(a) & 0xffffffff:x}" for a in v.flat), file=f)

            for p in range(steps):
                print(ids[p], file=f)
                x = emb[[ids[p]]]
                for l, d in enumerate(params):
                    h = norm(x, fixed(m["att"][l]))
                    q = linear(h, d["qkv"])
                    check(h); check(q)
                    u, v = q[0, :96].reshape(12, 4, 2).transpose(2, 0, 1)
                    co, si = table[p].T
                    q[0, :96] = rnd(np.stack((u * co - v * si, u * si + v * co), axis=-1), 32768).reshape(-1)
                    check(q)
                    cache[l].append(q[0, 64:].copy())
                    k, v = np.split(np.repeat(np.stack(cache[l]).reshape(p + 1, 8, 8), 2, axis=1), 2, axis=1)
                    ss = np.einsum("hd,thd->ht", q[0, :64].reshape(8, 8), k)
                    idx = rnd((ss.max(1, keepdims=True) - ss) * 11585, 1 << 34)
                    att = np.where(idx < 512, expo[idx.clip(0, 511)], 0)
                    outv = rnd(np.einsum("ht,thd->hd", att, v), att.sum(1, keepdims=True)).reshape(1, 64)
                    check(outv)
                    x = x + linear(outv, d["o"])
                    check(x)
                    h = norm(x, fixed(m["ff"][l]))
                    both = linear(h, d["ff"])
                    check(h); check(both)
                    gate, up = np.split(both, 2, axis=1)
                    idx = rnd(gate, 128) + 256
                    act = rnd(rnd(gate * np.where(idx < 0, 0, np.where(idx > 512, 65536, sig[idx.clip(0, 512)])), 65536) * up, 4096)
                    x = x + linear(act, d["down"])
                    check(act); check(x)
                h = norm(x, fixed(m["norm"]))
                check(h)
                peak = max(1, int(np.abs(h).max()))
                logits = (rnd(h * 127, peak) @ head.T)[0]
                if p >= 14:
                    ids.append(int(logits.argmax()))
                for j in range(32, 513, 32):
                    print(pack(logits[j - 32 : j], 32), int(logits[:j].argmax()), file=f)
    print(f"PREPARED turbo vectors: users={n_users} steps={steps}", flush=True)


if __name__ == "__main__":
    main()
