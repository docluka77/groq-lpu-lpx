"""Collect the seven verified four-block imports without merging chip-specific ties."""
from pathlib import Path
import json
import sys
from native_cluster_rebind import read_doc
from native_bank_grt import require,file_hash


def collect(roots):
    first=read_doc("lpu_blocks_1")
    require(len(roots)==7,"seven distinct LPUs required")
    got=[]
    for chip,root in enumerate(roots,1):
        d=json.loads((root/"audited.json").read_text())
        if chip==1:
            require(d==first,"reference run changed")
        require(d["chip"]==d["cut"]["chip"]==chip and d["blocks"]==first["blocks"],"master geometry")
        require(d["cut"]["source_sha256"]==read_doc("lpu_floorplans")["partitions"][chip]["sha256"]["lpu.v"],
                "unexpected logic input")
        require(d["cut"]["mxm_sha256"]==read_doc("mxm_reuse")["physical_input_sha256"],"unexpected MXM")
        require(d["unchanged_signal_pins"]==3419 and d["logic_after_ties"]==555697 and
                d["warnings"]=={"STA-1212":20},"LPU audit")
        require(d["sha256"]["block.lef"]==first["sha256"]["block.lef"] and
                d["sha256"]["views.json"]==first["sha256"]["views.json"],"abstract mismatch")
        require(all(file_hash(root/name)==sha for name,sha in d["sha256"].items()),"export changed")
        got.append(dict(chip=chip,source_sha256=d["cut"]["source_sha256"],cut_sha256=d["cut"]["cut_sha256"],
                        additional_ties=d["additional_ties"],sha256=d["sha256"]))
    require(len({d["sha256"]["floorplan.odb"] for d in got})==7,"reused database")
    return dict(host="rgsver/node02",cpus="38-39",container_limit_gib=10,concurrent_imports=1,
                tool=first["backend"],stage=first["stage"],routed=False,
                total_signal_terminals=sum(b["connected_signals"] for b in first["blocks"].values())*7,
                per_lpu=dict(standard_cells=422454,after_ties=555697,signal_pins=3419,
                             mxm=2,lmem=2,warnings=first["warnings"]),
                excluded="chip 0 east has a different MXM implementation",partitions=got)


if __name__=="__main__":
    print(json.dumps(collect(list(map(Path,sys.argv[1:]))),indent=2))
