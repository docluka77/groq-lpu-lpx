"""Validate the 13 real physical masters used at the parent cut."""
from collections import Counter
from pathlib import Path
import re
import sys
import json
from native_bank_grt import require,file_hash
from native_cluster_rebind import read_doc

def prepare(out,rows,imem,params,kv,kernel,*lpus):
    require(len(lpus)==8,"need eight distinct LPU exports")
    out.mkdir()
    masters={}
    def add(name,path,dirs,expected,source="global.odb"):
        key="groq_native_"+name
        if source:
            digest,src=(path/"inputs.sha256").read_text().splitlines()[0].split("  ",1)
            require(Path(src).name==source and digest==expected and file_hash(Path(src))==digest,key)
            old="groq_native_lpu" if name.startswith("lpu_") else key
            log=(path/"openroad.log").read_text()
            require(f"NATIVE_ABSTRACT_DONE {old} pins={sum(dirs)}" in log and "[ERROR" not in log,key)
            lef=path/"block.lef"
        else:
            lef=path
            old=key
            require(file_hash(lef)==expected,key)
        text=lef.read_text()
        require(text.count(old)==3 and "\nMACRO "+old+"\n" in text and "\nEND "+old+"\n" in text,key)
        pins=re.findall(r"^  PIN (\S+)\n(?:    USE \w+ ;\n)?    DIRECTION (\w+) ;",text,re.M)
        require(len(pins)==len(set(p for p,d in pins))==text.count("\n  PIN "),key)
        c=Counter(d for p,d in pins)
        require(c==Counter(INPUT=dirs[0],OUTPUT=dirs[1])+(Counter() if name.startswith("lpu_") else Counter(INOUT=2)),key)
        if old!=key:
            boxes=re.findall(r"LAYER M4 ;\s+RECT\s+([\d.]+) ([\d.]+) ([\d.]+) ([\d.]+) ;",text.split("\n  OBS")[0])
            require(len(boxes)==3419,key)
            # OpenDB emits pins in database order. Reconstruct the Tcl
            # dictionary ordering used by the pin placement loop.
            def order(item):
                return [int(p) if p.isdigit() else p for p in re.split(r"(\d+)",item[0][0])]
            for i,((name_pin,_),b) in enumerate(sorted(zip(pins,boxes),key=order)):
                x=0 if i<1710 else 863916
                y=21600+(i%1710)*480
                require(tuple(round(float(a)*1000) for a in b)==(x,y,x+84,y+24),key+" pin geometry "+name_pin)
        dest=out/(key+".lef")
        dest.write_text(text.replace(old,key))
        size,=re.findall(r"^  SIZE ([\d.]+) BY ([\d.]+) ;",text,re.M)
        masters[key]=dict(inputs=dirs[0],outputs=dirs[1],size_um=list(map(float,size)),
                          source_sha256=expected,abstract_sha256=file_hash(lef),lef_sha256=file_hash(dest))
    add("rows",rows,(537,512),read_doc("rows_repair")["sha256"]["rows.lef"],None)
    add("imem",imem,(166,1195),read_doc("imem_trunks")["sha256"]["global.odb"])
    add("params",params,(340,1536),read_doc("cfg_paired")["sha256"]["global.odb"])
    add("kv",kv,(525,514),read_doc("memory_repair")["kv"]["sha256"]["global.odb"])
    add("kernel",kernel,(158,144),read_doc("matrix_storage")["profiles"]["kernel"]["route"]["sha256"]["global.odb"])
    parts=read_doc("lpu_floorplans")["partitions"]
    for i,path in enumerate(lpus):
        add("lpu_"+str(i),path,(1755,1664),parts[i]["sha256"]["floorplan.odb"],"floorplan.odb")
    require(len({v["abstract_sha256"] for k,v in masters.items() if "_lpu_" in k})==1,"LPU geometry differs")
    print(json.dumps(masters,indent=2))

if __name__=="__main__":
    prepare(*map(Path,sys.argv[1:]))
