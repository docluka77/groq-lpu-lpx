"""Wide Python arithmetic for a saturated burst, bubbles and error conditions."""
from math import isqrt
from pathlib import Path
from random import Random
import sys


def rnd(a, d):
    return (-1 if a < 0 else 1) * ((abs(a) + d//2)//d)


def cases():
    rng = Random(9720)
    limits = [0, 1, 2, 3, (1 << 16)-1, 1 << 16, (1 << 31)-1, 1 << 31, (1 << 32)-1]
    for i in range(4096):
        valid = int(i < 1024 or i % 7 not in (1, 3))
        n = rng.randrange(-(1 << 63), 1 << 63)
        d = rng.getrandbits(32)
        if i < 1024:
            d = limits[i % len(limits)]
            n = [-1, 0, 1, d//2, -d//2, (1 << 63)-1, -(1 << 63),
                 1 << 31, -(1 << 31), -(1 << 31)-1, 2147483647, -2147483647][(i//9)%12]
        elif i < 3072:
            n = rng.randrange(-(1 << 31), 1 << 31) * d + rng.randrange(-d//2, d//2+1)
        q = rnd(n, d) if d else 0
        fault = int(not d or not -(1 << 31) <= q < (1 << 31))
        root = rng.getrandbits(64) if i > 128 else (limits[i%9]**2+(i//9)%3-1) % (1 << 64)
        gap = ((i % 514) * (1 << 34)) // 11585 if i < 1024 else rng.getrandbits(31)
        mask = int(i % 23 == 7)
        index = rnd(gap * 11585, 1 << 34)
        zero = int(bool(mask) or index >= 512)
        op = (1,2,3,8)[i%4]
        a,b,c,e = [rng.randrange(-200000,200000) for _ in range(4)]
        if op == 8:
            b = rng.randrange(65537)
        y = {1:a+b, 2:a*b, 3:rnd(a*b+c*e,32768), 8:rnd(rnd(a*b,65536)*c,4096)}[op]
        yield [valid,n,d,q,fault,root,isqrt(root),gap,mask,index,zero,op,a,b,c,e,y]


with (Path(sys.argv[1])/"pipeline.txt").open("w") as stream:
    for row in cases():
        print(*(f"{x % (1 << 64):016x}" for x in row),file=stream)
