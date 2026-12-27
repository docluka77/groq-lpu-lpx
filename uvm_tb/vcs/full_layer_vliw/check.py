"""Independent PyTorch checkpoint reader, dense integer oracle and FP32 teacher."""
from hashlib import sha256
from pathlib import Path
import json
import math
import os
import sys

import torch
import torch.nn.functional as F

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stories_head.vectors import read_assets, prefill

NAMES = ["rms_attention", "qkv", "rope_qkv", "kv", "attention", "o", "skip",
         "rms_ffn", "gate_up", "swiglu", "down", "residual"]
MASK = torch.ones(16, 16, dtype=torch.bool).tril()
ANGLES = torch.outer(torch.arange(16).double(), 10000. ** (-torch.arange(4).double() / 4))


def nearest(x, d):
    return torch.sign(x) * ((x.abs() + d // 2) // d)


def q12(t):
    return torch.round(t.double() * 4096).long()


def norm(t, gamma, integer):
    if not integer:
        return t * torch.rsqrt(t.square().mean(-1, keepdim=True) + 1e-5) * gamma
    variances = (t * t).sum(1) // 64 + 168
    divisor = torch.tensor([math.isqrt(int(n)) for n in variances])[:, None]
    return nearest(t * q12(gamma), divisor)


def project(t, w, integer):
    if not integer:
        return F.linear(t, w)
    # No chip order, byte planes, tile padding, cfg addresses or device scales.
    amax = t.abs().amax(1, keepdim=True).clamp_min(1)
    step = w.double().abs().amax(1).clamp_min(1e-12) / 127.
    weight = torch.round(w.double() / step[:, None]).long()
    scale = torch.round(step * 2**24).long()
    dot = nearest(t * 127, amax) @ weight.T
    if int(dot.abs().max()) * int(amax.max()) * int(scale.max()) + (127 << 23) >= 2**63:
        raise OverflowError("dequant product")
    return nearest(dot * amax * scale, 127 << 24)


def rotary(t, integer):
    pairs = t.reshape(16, -1, 4, 2)
    if not integer:
        angle = ANGLES.float()
        phase = torch.polar(torch.ones_like(angle), angle)[:, None, :]
        return torch.view_as_real(torch.view_as_complex(pairs.contiguous()) * phase).reshape_as(t)
    c = torch.round(ANGLES.cos() * 32768).long()[:, None, :]
    s = torch.round(ANGLES.sin() * 32768).long()[:, None, :]
    u, v = pairs.unbind(-1)
    out = torch.stack((u*c-v*s, u*s+v*c), -1)
    return nearest(out, 32768).reshape_as(t)


def attention(q, k, v, integer):
    q = q.reshape(16, 8, 8).transpose(0, 1)
    k, v = [x.reshape(16, 4, 8).transpose(0, 1).repeat_interleave(2, 0) for x in (k, v)]
    score = torch.bmm(q, k.transpose(1, 2))
    if integer:
        maximum = score.masked_fill(~MASK, -(1 << 60)).amax(-1, keepdim=True)
        bins = nearest((maximum-score)*11585, 1 << 34)
        # Evaluate the exponential directly at the quantized argument, without reading a LUT.
        weights = torch.round(torch.exp(-bins.clamp_min(0).double()/32) * 65536).long()
        weights.masked_fill_(~MASK | (bins >= 512), 0)
        den = weights.sum(-1, keepdim=True)
        ctx = nearest(torch.bmm(weights, v), den)
        detail = torch.cat([den, score.masked_fill(~MASK, 0), weights], -1)
    else:
        detail = torch.softmax((score / math.sqrt(8)).masked_fill(~MASK, -torch.inf), dim=-1)
        ctx = torch.bmm(detail, v)
    return ctx.transpose(0, 1).reshape(16, 64), detail.transpose(0, 1)


def trajectory(model, ids, integer):
    x = model["emb"][ids]
    if integer:
        x = q12(x)
    for l in range(5):
        def linear(t, key):
            return project(t, model[key][l], integer)

        h = norm(x, model["att"][l], integer)
        q, k, v = [linear(h, key) for key in ("q", "k", "v")]
        raw = torch.cat([q, k, v], 1)
        q, k = rotary(q, integer), rotary(k, integer)
        rot = torch.cat([q, k, v], 1)
        ctx, softmax = attention(q, k, v, integer)
        o = linear(ctx, "o")
        skip = x + o
        z = norm(skip, model["ff"][l], integer)
        g, u = linear(z, "gate"), linear(z, "up")
        if integer:
            bins = nearest(g, 128)
            sig = torch.round(torch.sigmoid(bins.double()/32)*65536).long()
            sig[bins < -256] = 0
            sig[bins > 256] = 65536
            act = nearest(nearest(g * sig, 65536) * u, 4096)
        else:
            act = F.silu(g) * u
        down = linear(act, "down")
        x = skip + down
        yield [h, raw, rot, rot[:, 64:], ctx, o, skip, z, torch.cat([g,u], 1), act, down, x], softmax
    if not integer:
        torch.testing.assert_close(norm(x, model["norm"], False), prefill(model, ids), atol=1e-5, rtol=1e-5)


def parse(path):
    values = {}
    for line in path.read_text().splitlines():
        l, stage, r, part, *data = map(int, line.split())
        key = l, stage, r, part
        if key in values:
            raise AssertionError(f"duplicate {key}")
        values[key] = data
    return values


def exact(actual, expected, location):
    if actual.shape != expected.shape:
        raise AssertionError(f"{location} shape {actual.shape} != {expected.shape}")
    mismatch = (actual != expected).nonzero()
    if mismatch.numel():
        index = tuple(mismatch[0].tolist())
        raise AssertionError(f"{location} {index} RTL={actual[index]} expected={expected[index]}")
    return actual.numel()


def stats(a, b):
    a, b = a.double().flatten(), b.double().flatten()
    delta = a - b
    return dict(cosine=F.cosine_similarity(a, b, dim=0).item(),
                rmse=delta.square().mean().sqrt().item(), max_abs=delta.abs().max().item())


def compare(values, integer, teacher):
    def tensor(l, s, pieces=1):
        return torch.tensor([[values.pop((l, s, r, p)) for p in range(pieces)] for r in range(16)])

    checked = 0
    report = []
    for l in range(5):
        ref, attention_ref = integer[l]
        fp, prob = teacher[l]
        metrics = {}
        for i, key in enumerate(NAMES):
            sample = tensor(l, i + 1).squeeze(1)
            checked += exact(sample, ref[i], (l, key))
            metrics[key] = stats(sample.double() / 4096, fp[i])
        a = tensor(l, 13, 8)
        checked += exact(a, attention_ref, (l, "softmax den/score/exp"))
        den, weights = a[:, :, :1], a[:, :, 17:]
        if (den <= 0).any() or (den != weights.sum(2, keepdim=True)).any() or weights.transpose(0,1)[:, ~MASK].any():
            raise AssertionError(f"invalid causal softmax in layer {l}")
        actual_probs = weights.double() / den
        metrics["probability"] = stats(actual_probs, prob)
        # A second, local diagnostic isolates the LUT and fixed scaling from
        # projection/propagation error. It is not the independent FP32 teacher.
        logits = a[:, :, 1:17].double() / (2**24 * math.sqrt(8))
        local = torch.softmax(logits.masked_fill(~MASK[:, None, :], -torch.inf), dim=-1)
        metrics["softmax_same_scores"] = stats(actual_probs, local)
        # A one-token-only attention path would return V at position 15.
        v_last = ref[3][-1, 32:].reshape(4, 8).repeat_interleave(2, 0)
        history_lanes = int((ref[4][-1].reshape(8, 8) != v_last).sum())
        down_lanes = int((ref[-1] != ref[6]).sum())
        if not history_lanes or not down_lanes:
            raise AssertionError(f"degenerate attention or FFN fixture at layer {l}")
        metrics["last_position_lanes_different_from_self_only"] = history_lanes
        metrics["residual_lanes_changed_by_down"] = down_lanes
        report.append(metrics)
    output = tensor(4, 14, 16).reshape(16, 64)
    checked += exact(output, integer[4][0][-1], "readout")
    if values:
        raise AssertionError(f"unconsumed trace records {len(values)}")
    return dict(exact_values=checked, layers=report)


def challenge(trace, integer, teacher):
    """Reject one-bit changes in independent, in-memory copies of observed records."""
    targets = {
        "rope": ((0, 3, 15, 0), 95),
        "cached_value": ((1, 4, 0, 0), 63),
        "normalizer": ((2, 13, 15, 7), 0),
        "gate_tail": ((3, 9, 15, 0), 171),
        "up_tail": ((3, 9, 15, 0), 343),
        "down": ((4, 11, 15, 0), 63),
        "port": ((4, 14, 15, 15), 3),
    }
    for name, (key, lane) in targets.items():
        changed = trace.copy()
        changed[key] = trace[key].copy()
        changed[key][lane] ^= 1
        try:
            compare(changed, integer, teacher)
        except AssertionError as exc:
            if "RTL=" not in str(exc):
                raise
        else:
            raise AssertionError(f"missed {name} mutation")
    return list(targets)


def main(root):
    model, tok = read_assets(Path(os.environ["STORIES_MODEL"]))
    prompts = ["Once upon a time, there was a little girl named Lily. She lived with her family.",
               "A small brown dog was looking for a friend in the forest when he saw a bird."]
    summary = {}
    for name, prompt, seeds in (("story", prompts[0], (9710, 9711)), ("alternate", prompts[1], (9712,))):
        ids = ([tok.bos_id()] + tok.encode(prompt))[:16]
        loaded = [int(v,16) for v in (root/name/"tokens.hex").read_text().splitlines()]
        if loaded != ids:
            raise AssertionError("tokenizer mismatch")
        integer = list(trajectory(model, ids, True))
        teacher = list(trajectory(model, ids, False))
        first = None
        for seed in seeds:
            path, = root.glob(f"*_full_test_{seed}/trace.txt")
            trace = parse(path)
            if first is None:
                first = trace
            elif first != trace:
                raise AssertionError("split history differs from full prefill")
            result = compare(trace.copy(), integer, teacher)
            if seed == 9710:
                result["rejected_trace_mutations"] = challenge(trace, integer, teacher)
            summary[str(seed)] = dict(ids=ids, trace_sha256=sha256(path.read_bytes()).hexdigest(), **result)
            print(seed, result["exact_values"], "exact, layer cosine",
                  [round(x["residual"]["cosine"], 7) for x in result["layers"]], flush=True)
    (root/"comparison.json").write_text(json.dumps(summary, indent=2, allow_nan=False) + "\n")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
