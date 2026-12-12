"""Independent signed INT8 GEMV and ties-to-even conversion via PyTorch."""
import sys
from pathlib import Path
import torch

torch.set_num_threads(1)
g = torch.Generator().manual_seed(875001)
def packed(word):
    return bytes(int(v) & 255 for v in word.flip(0)).hex()

with (Path(sys.argv[1]) / 'kernel.hex').open('w') as out:
    for chip in range(8):
        w = torch.randint(-7, 8, (16, 16), generator=g, dtype=torch.int32)
        # Fixed extreme columns guarantee both saturation polarities.
        w[:, 0], w[:, 1] = 7, -7
        x = torch.randint(-128, 128, (128, 16), generator=g, dtype=torch.int32)
        x[:16] = torch.eye(16, dtype=torch.int32) * 16
        x[16] = -128
        x[17] = 127
        x[18] = 0
        y = torch.round((x @ w).to(torch.float64) / 32).clip(-128,127).int()
        assert (y==127).any() and (y==-128).any()
        for row in torch.cat([w,x,y]):
            print(packed(row),file=out)
