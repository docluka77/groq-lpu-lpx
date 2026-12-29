"""Check DC signoff names against all 512 SRAMs and 1249 sequential cells."""
from collections import Counter
from pathlib import Path
import re
import sys

from native_arithmetic import bindings, TOP
from native_bank_receipt import require
from native_outer_boxes import check
from native_prefetch_population import population, dc_names, PREFIX


def test(prior, current):
    expected=population(prior,current)
    names=dc_names(expected)
    mapped=(current/"outer.v").read_text().split("module groq_native_imem (",1)
    require(len(mapped)==2, "wrong IMEM")
    modules=dict(re.findall(r"^module (groq_banked_sram_W144_AW15_\d+) \((.*?)^endmodule",mapped[0],re.M|re.S))
    imem=mapped[1].split("endmodule",1)[0]
    banks=re.findall(r"^  (groq_banked_sram_W144_AW15_\d+) (banks_\d+__bank) ",imem,re.M)
    require(len(modules)==len(banks)==8,"wrong banks")
    seq={PREFIX+n for n in re.findall(r"^  FD\w* (\S+) ",imem,re.M)}
    ram=set()
    for module,bank in banks:
        seq.update(PREFIX+bank+"/"+n for n in re.findall(r"^  FD\w* (\S+) ",modules[module],re.M))
        ram.update(PREFIX+bank+"/"+n for n in re.findall(r"^  fakeram7_2048x39 (\S+) ",modules[module],re.M))
    require(len(seq)==1249 and seq=={names[r] for r,k in expected.items() if r.startswith(PREFIX) and k=="cell"},
            "sequential instance coverage")
    pins=Counter(names[r].rsplit("/",1)[0] for r,k in expected.items() if r.startswith(PREFIX) and k=="pin")
    require(len(ram)==512 and pins==Counter({n:53 for n in ram}),"SRAM pin coverage")
    boxes=(current/"pre_match_boxes.rpt").read_text()
    require(sum(check(boxes,prefetch=True).values())==769,"boundary")
    wrong=boxes.replace("banks_0__bank/hard_depth_0__width_0__ram","banks_0__bank/hard_depth_1__width_0__ram",1)
    try:
        check(wrong,prefetch=True)
    except ValueError as err:
        require(str(err)=="wrong instance binding or duplicate path","wrong reason")
    else:
        raise RuntimeError("wrong depth accepted")
    require(len(bindings(current,(current/"fm.log").read_text()))==7168,"cut drift")
    print("PREFETCH_NAMES_PASS 1249 cells, 512 RAMs x 53 pins, 7168 cuts, wrong depth rejected")


if __name__=="__main__":
    test(*map(Path,sys.argv[1:]))
