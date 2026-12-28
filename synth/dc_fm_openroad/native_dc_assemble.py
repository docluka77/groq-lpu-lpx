"""Reassemble DC exports by dependency order without any interface DDC."""
from collections import Counter
from pathlib import Path
import hashlib
import json
import re
import sys


def check(cond, why):
    if not cond:
        raise ValueError(why)


ADAPTER = "groq_native_lpu_link"


def read_manifest(root, work, subtree=None):
    order = (root/"plan.txt").read_text().splitlines()
    check(len(order)==len(set(order))==42 and order[-1]=="groq_native_cluster", "plan mismatch")
    done = {}
    for base in work:
        log = (base/"dc.log").read_text()
        check(not re.search(r"^(Error:|Out of memory|Warning: .*\(LINK-[0-9]+\))", log,re.M),
              "link or compile errors in " + str(base))
        links = re.findall(r"^ADAPTER_EXPORTED (\S+) (\d+) (\d+)$",log,re.M)
        if links:
            check(links==[(order[17],"1810","1827")] and ADAPTER not in order,
                  f"invalid link wrapper {links}")
            order.insert(20, ADAPTER)
            done[ADAPTER]=base
        for name in re.findall(r"^SHARD_DONE (\S+)$",log,re.M):
            check(name in order and name not in done, f"duplicate or unknown export {name}")
            done[name]=base
    if subtree is None:
        check(list(done)==order[:len(done)], "incomplete sequence")
    else:
        check(subtree in done, f"missing requested design {subtree}")
        # Audit the transitive closure. Do not require unrelated partitions.
        needed={subtree}
        for name in reversed(order):
            if name not in needed:
                continue
            check(name in done, "missing dependency "+name)
            report=(done[name]/"blocks"/(name+".ref")).read_text()
            for sub in order:
                if re.search(r"^"+re.escape(sub)+r"\s",report,re.M):
                    needed.add(sub)
        done={name:done[name] for name in order if name in needed}
        order=list(done)
    return order,done


def collect(root,work,final=None,subtree=None):
    order,done = read_manifest(root,work,subtree)
    expected={ADAPTER:32, "groq_native_cluster":944, "groq_lpu_top":32, "groq_dragonfly_8chip_cluster":256,
              "groq_native_imem":512, "groq_native_kv":64, "groq_native_params":80,
              "groq_matvec_cluster":288, "groq_linear32":288}
    macro="fakeram7_2048x39"
    blocks = []
    names = set()
    count = {macro:1}
    definitions = re.compile(r"^[ \t]*module\s+(\S+)\s*\(", re.M)
    edges = re.compile(r"^[ \t]+(groq_\S+|fakeram\S+)\s+\S+\s+\(", re.M)
    for design,base in done.items():
        file=base/"verilog"/(design+".v")
        raw=file.read_bytes()
        text=raw.decode()
        mods = definitions.findall(text)
        check(len(mods)==len(set(mods))==text.count("endmodule") and design in mods,
              f"bad module list {design}")
        check(not names.intersection(mods), "duplicate definition")
        check(all(m == design or m.startswith(design+"_") for m in mods), f"foreign body in {design}")
        check(not re.search(r"^\s*(GTECH_|\$_|SEQGEN|SELECT_OP)",text,re.M), "unmapped logic")
        names.update(mods)
        impl = re.split(r"\bmodule\s+"+re.escape(design)+r"\s*\(",text,1)[1].split("endmodule",1)[0]
        if design.startswith("groq_dragonfly_8chip_cluster_"):
            from native_dc_channel import audit
            audit(text)
        refs=Counter(edges.findall(impl))
        refs={k:v for k,v in refs.items() if k not in mods}
        report=(base/"blocks"/(design+".ref")).read_text()
        rows = {}
        for ref in [*order,macro]:
            if not re.search(r"^"+re.escape(ref)+r"\s",report,re.M):
                continue
            match, = re.findall(r"^"+re.escape(ref)+r"\s+[.\dEe+-]+\s+(\d+)\s+[.\dEe+-]+\s+([a-z, ]+)$", report,re.M)
            check("d" in match[1].replace(" ","").split(","), f"unlocked {ref}")
            rows[ref]=int(match[0])
        if design==ADAPTER:
            from native_dc_link_audit import inspect
            core=(root/'plan.txt').read_text().splitlines()[17]
            inspect(file,core)
            check(len(mods)==1 and len(rows)==1 and sum(rows.values())==1 and
                  next(iter(rows))==core, "invalid LPU wiring")
        if design.startswith("groq_dragonfly_8chip_cluster") and ADAPTER in order:
            check(rows.get(ADAPTER)==8, "expected eight links")
        check(refs==rows, f"{design} gates {refs} vs DC {rows}")
        check(all(ref in count for ref in refs), f"unresolved design {design}")
        count[design] = sum(count[k]*n for k,n in refs.items())
        for prefix,n in expected.items():
            if design==prefix or design.startswith(prefix+"_"):
                check(count[design]==n, f"{design} macro count {count[design]} != {n}")
        blocks.append(dict(design=design, references=refs, expanded_macros=count[design],
                           gate_sha256=hashlib.sha256(raw).hexdigest()))
    info=dict(completed=len(done), planned=len(order), definitions=len(names), blocks=blocks)
    if final:
        check(len(done)==len(order) and macro not in names, "incomplete")
        reachable=Counter({order[-1]:1})
        for b in reversed(blocks):
            n=reachable[b['design']]
            check(n>0, "unreachable design " + b['design'])
            for k,v in b['references'].items():
                reachable[k]+=v*n
        check(reachable[macro]==count[order[-1]], "top count mismatch")
        if subtree is None:
            check(reachable[macro]==944, "cluster count mismatch")
            for key, target in [("groq_lpu_top",8),("groq_mxm_slice",16),("groq_mxm_mul8s",4096),
                            ("groq_native_rows",62),("groq_vxm_q12_lane",16)]:
                check(sum(n for k,n in reachable.items() if k==key or k.startswith(key+"_"))==target, key)
        with final.open('xb') as out:
            for name,base in done.items():
                out.write((base/"verilog"/(name+".v")).read_bytes()+b"\n")
        info["expanded_instances"]=reachable
        info["netlist_sha256"]=hashlib.sha256(final.read_bytes()).hexdigest()
    return info


if __name__ == "__main__":
    subtree=None
    if sys.argv[1]=="--subtree":
        subtree=sys.argv[2]
        check(subtree!="groq_native_cluster", "use complete cluster mode")
        del sys.argv[1:3]
    roots=[Path(p) for p in sys.argv[2:]]
    print(json.dumps(collect(Path.cwd(),roots,None if sys.argv[1]=='--partial' else Path(sys.argv[1]),subtree),indent=2))
