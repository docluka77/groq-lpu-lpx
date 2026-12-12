"""Independent Q5, single-head, pre-norm causal Transformer fixtures."""
import sys
from pathlib import Path
import torch

torch.set_num_threads(1)
def sat(t):
    return t.clamp(-128,127).int()

def linear(a,b):
    return sat(torch.round((a @ b).double()/32))

def norm(x):
    divisor = torch.sqrt((x.square().sum(-1,keepdim=True)+16).double()).floor()
    return sat(torch.trunc((128*x)/divisor))

def causal(x):
    allowed = torch.ones((16,16),dtype=torch.bool).tril()
    logits = (x.double()/8).masked_fill(~allowed,-torch.inf)
    weights = torch.round(torch.exp(logits-logits.amax(-1,keepdim=True))*4096)
    return ((32*weights/weights.sum(-1,keepdim=True))+.5).floor().int()

def emit(out, values):
    for row in values:
        print(bytes(int(v)&255 for v in row.flip(0)).hex(),file=out)

def create(path,seed):
    g=torch.Generator().manual_seed(seed)
    with path.open('w') as out:
        for stream in range(8):
            x=torch.randint(-47,48,(16,16),generator=g,dtype=torch.int32)
            w=[torch.randint(-6,7,(16,16),generator=g,dtype=torch.int32) for _ in range(6)]
            xn=norm(x)
            q,k,v=[linear(xn,a) for a in w[:3]]
            score=linear(q,k.T)
            a=causal(score)
            av=linear(a,v)
            proj=linear(av,w[3])
            skip=sat(x+proj)
            ff_in=norm(skip)
            up=linear(ff_in,w[4])
            act=up.relu()
            down=linear(act,w[5])
            result=sat(skip+down)
            for matrix in [x,*w,xn,q,k,v,score,a,av,proj,skip,ff_in,up,act,down,result]:
                emit(out,matrix)

for seed in [88101,88102]:
    create(Path(sys.argv[1])/f'block{seed}.hex',seed)
