"""Predict the new outer point population from independently audited inputs."""
from collections import Counter
from pathlib import Path
import json
import re
import sys

from native_arithmetic import KIND, PAIR, TOP, operators, script, verify_population
from native_bank_receipt import require, digest
from native_hierarchy_proof import receipt
from native_outer_boxes import imem_dc_name
from native_prefetch_visibility import unused

PREFIX = TOP+"/imem/"


def population(prior, path):
    old = receipt("arithmetic_fm")
    require(digest(prior/"passing.rpt")==old["sha256"]["passing.rpt"] and
            old["outer_proven"] and old["missing_original"]==0, "unaudited base")
    expected = {}
    replaced = set()
    for kind, ref, other, impl in PAIR.findall((prior/"passing.rpt").read_text()):
        if kind=="Cut":
            continue
        require(ref==impl and KIND[kind]==KIND[other] and ref not in expected,ref)
        if ref.startswith(PREFIX+"icu/"):
            require(KIND[kind]=="cell",ref)
            replaced.add(ref)
        else:
            expected[ref]=KIND[kind]
    require(len(replaced)==872 and len(expected)==86765-872,"old ICU point count")
    regs = ["full_q_reg","halt_q_reg","returned_q_reg"]
    for name, width in (("timer",16),("pc",16),("next_addr",15),("response_addr",15)):
        regs.extend(f"{name}_q_reg[{b}]" for b in range(width))
    regs.extend(f"issue_q_reg[{slot}][{b}]" for slot in range(8) for b in range(144))
    for name in regs:
        require(PREFIX+name not in expected,"overlap "+name)
        expected[PREFIX+name]="cell"
    require(len(regs)==1217 and len(expected)==87110,"new population")
    imem = Counter(k for n,k in expected.items() if n.startswith(PREFIX))
    require(imem=={"cell":1249, "pin":27136}, "IMEM boundary")
    net=path/"outer.v"
    require(digest(net)=="f330785607a1c741be123b36912211c1de6322f19a0a328cac5a9ac4f7655098","different netlist")
    require((path/"proof.tcl").read_text()==script() and (path/"ops.names").read_text()==operators(net),
            "different proof or cuts")
    return expected


def dc_names(expected):
    names={}
    for ref, kind in expected.items():
        if not ref.startswith(PREFIX):
            names[ref]=ref
            continue
        path=ref[len(TOP)+1:]
        if kind=="pin":
            # Memory pin names keep bus subscripts. Only instance names change.
            inst, pin=path.rsplit("/",1)
            names[ref]=TOP+"/"+imem_dc_name(inst)+"/"+pin
        else:
            require(kind=="cell","unknown point type")
            names[ref]=TOP+"/"+imem_dc_name(path)
    require(len(set(names.values()))==len(expected),"DC name collision")
    return names


def check(prior,path):
    expected=population(prior,path)
    # The SVF change_names guide renames the reference as well. Each
    # post-guide pair must still match bit for bit and name for name.
    names=dc_names(expected)
    dead=unused(path/"outer.v")
    require(len(dead)==852 and all(expected[r]=="cell" for r in dead),"unused issue registers")
    guided={names[ref]:kind for ref,kind in expected.items() if ref not in dead}
    require(len(guided)==86258,"integrated reference")
    data=verify_population(path,guided,prefetch=True)
    require(data["outer_proven"] and data["counts"]["Passing"]==93426 and
            data["cuts"]==7168 and data["missing_original"]==0, "incomplete proof")
    data["unused_issue_cells"]=len(dead)
    data["standalone_imem_passing"]=receipt("prefetch_lec")["passing"]
    return data


if __name__=="__main__":
    print(json.dumps(check(*map(Path,sys.argv[1:])),indent=2))
