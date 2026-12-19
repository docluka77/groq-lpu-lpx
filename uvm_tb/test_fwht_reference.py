"""Compare BF16 words against a dense, independent Walsh matrix on CPU."""
import sys
from pathlib import Path
import torch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sw.groq_commercial_32k_7b_eval import rtl_fwht16_bf16


def test_fwht(output=None):
    torch.set_num_threads(1)
    # The ingress alignment is exact when exponents are equal. Include
    # extreme exponents and both signs without overflowing the FP64 oracle.
    gen = torch.Generator().manual_seed(1925)
    exp = torch.arange(1, 255).repeat_interleave(8).reshape(-1, 1)
    mant = torch.randint(128, 256, (len(exp), 16), generator=gen)
    signs = 2 * torch.randint(2, mant.shape, generator=gen) - 1
    x = torch.ldexp((mant * signs).double(), exp - 134)
    x = torch.cat((x, torch.tensor([[1., 1./256.] + [0.]*14, [0.]*16,
                                    [1., 1.5/256.] + [0.]*14], dtype=torch.float64)))
    h = torch.tensor([[(-1)**bin(i & j).count("1") for j in range(16)]
                      for i in range(16)], dtype=torch.float64)
    # Model flush-to-zero after rounding and finite saturation.
    limit = float(torch.finfo(torch.bfloat16).max)
    ref = (x @ h / 4).clamp(-limit, limit).bfloat16()
    ref[ref.abs() < torch.finfo(torch.bfloat16).tiny] = 0
    got = rtl_fwht16_bf16(x.bfloat16()).contiguous()
    assert torch.equal(ref.view(torch.int16), got.view(torch.int16))
    special = torch.tensor([[float("inf"), 1.] + [0.]*14,
                            [float("nan"), -1.] + [0.]*14], dtype=torch.bfloat16)
    special.view(torch.int16)[1, 0] = -63  # 0xffc1, NaN with non-default payload
    assert torch.equal(special.view(torch.int16), rtl_fwht16_bf16(special).view(torch.int16))
    if output is not None:
        def pack(words):
            return "".join(f"{w & 0xffff:04x}" for w in reversed(words))
        with Path(output).open("w") as stream:
            for inp, expected, flag in ((x.bfloat16(), ref, 0), (special, special, 1)):
                for a, b in zip(inp.view(torch.int16).tolist(), expected.view(torch.int16).tolist()):
                    print(pack(a), pack(b), flag, file=stream)
    print("FWHT_REFERENCE_PASS words=%d" % (x.numel() + special.numel()))


if __name__ == "__main__":
    test_fwht(sys.argv[1] if len(sys.argv) > 1 else None)
