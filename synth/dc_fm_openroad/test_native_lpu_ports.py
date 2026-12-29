"""Mutation controls for the native LPU physical partition audit."""
from contextlib import ExitStack
from pathlib import Path
import mmap
import sys

from native_bank_grt import require
from native_lpu_ports import TOP,LPU,module
from native_lpu_ports_check import observe


def test(old,new):
    k=LPU%0
    with ExitStack() as ctx:
        a,b=[ctx.enter_context(mmap.mmap(ctx.enter_context(f.open('rb')).fileno(),0,access=mmap.ACCESS_READ))
             for f in (old,new)]
        child=a[slice(*module(a,k))]
        gate=b[slice(*module(b,k))]
        parent=a[slice(*module(a,TOP))]
        mapped=b[slice(*module(b,TOP))]
    for old_pin,new_pin,label in (
        (b" = stream_data_west_o[14335:14208]",b" = stream_data_west_o[14334:14207]","readback shift"),
        (b" = stream_valid_east_o[112]",b" = stream_valid_east_o[111]","east valid"),
        (b" = stream_valid_west_o[111]",b" = stream_valid_west_o[112]","west valid"),
        (b"assign mem_sleep_n_i = 4'hf;",b"assign mem_sleep_n_i = 4'he;","tie value")):
        require(gate.count(old_pin)==1,"mutation site "+label)
        try:
            observe(child,gate.replace(old_pin,new_pin),parent,mapped,k)
        except ValueError as err:
            require(str(err) in ("wrong output slice","wrong constant"),"unrelated rejection "+str(err))
            print("REJECTED",label)
        else:
            raise AssertionError(label)
    extra=br"  assign added_reader = \gen_chip[0].edat_unused [0];"+b"\n"
    try:
        observe(child,gate,parent+extra,mapped+extra,k)
    except ValueError as err:
        require(str(err)=="missing projected output","unrelated rejection "+str(err))
        print("REJECTED new reader")
    else:
        raise AssertionError("lost reader")


if __name__=="__main__":
    test(*map(Path,sys.argv[1:]))
