"""Reconcile the saved LPU CTS checkpoint and a separate OpenROAD restart."""
from collections import Counter
import json
import re
import subprocess
import sys
from pathlib import Path

from native_cluster_rebind import read_doc
from native_bank_grt import require,single,file_hash


def check(cts,resume):
    logs=[]
    for path in (cts,resume):
        subprocess.run(["sha256sum","--quiet","-c","inputs.sha256"],cwd=path,check=True)
        text=(path/"openroad.log").read_text().split("[INFO GRT-0020]")[0]
        require("ORD-2011" not in text and "[ERROR" not in text,"incomplete load")
        logs.append(text)
    first,second=logs
    original=read_doc("lpu_blocks_1")
    hashes={Path(f).name:h for h,f in (line.split(None,1) for line in (cts/"inputs.sha256").read_text().splitlines())}
    require(all(hashes[k]==original["sha256"][k] for k in ("floorplan.odb","floorplan.sdc")),"wrong floorplan")
    prefix=Path(__file__).with_name("native_lpu_route.tcl").read_text().split('puts "LPU_CTS_DONE"')[0]
    require((cts/"run.tcl").read_text().startswith(prefix),"placement flow drift")
    require(re.findall(r"^LPU_SAVED (\w+)",first,re.M)==["placed","sized","legal","post_cts"],"checkpoint set")
    require("LPU_RESUME post_cts" in second,"missing restart")
    def slack(log):
        pair=re.findall(r"^worst slack ([-.\d]+)$",log,re.M)
        require(len(pair)==2,"WNS count")
        return dict(setup_ps=float(pair[0]),hold_ps=float(pair[1]),tns_ps=float(single(r"^tns ([-.\d]+)$",log)))
    require(slack(first)==slack(second),"CTS timing mismatch")
    for f in ("post_cts.odb","post_cts.sdc"):
        require(file_hash(cts/f)+"  "+str(cts/f) in (resume/"inputs.sha256").read_text(),"restart source "+f)
    sdc=(cts/"post_cts.sdc").read_text()
    require("create_clock -name core -period 2000.0000" in sdc and
            "set_propagated_clock [get_clocks {core}]" in sdc and "set_case_analysis 1 [get_ports {rst_n}]" in sdc,
            "clock/reset")
    for k,n in (("input",1753),("output",1664)):
        require(len(re.findall(r"^set_"+k+r"_delay 200\.0000 ",sdc,re.M))==n,k)
    nets=re.findall(r'^\[INFO CTS-0098\] Clock net "([^"]+)"',first,re.M)
    sinks=re.findall(r"^\[INFO CTS-0099\]\s+Sinks (\d+)",first,re.M)
    depths=re.findall(r"^\[INFO CTS-0102\]\s+Path depth (\d+) - (\d+)",first,re.M)
    require(nets==["clk","clk_regs"] and len(sinks)==len(depths)==2,"CTS report")
    added,changed=single(r"^\[INFO RSZ-0038\] Inserted (\d+) buffers in (\d+) nets\.",first)
    sizes=single(r"^\[INFO RSZ-0039\] Resized (\d+) instances\.",first)
    return dict(host="rgsver/node02",tool=single(r"^OpenROAD (\S+)",first),cpus="38-39",
                chip=1,stage="legal placement and CTS, independently reloaded, pre-route RC",period_ns=2,
                limits_gib=[16,18],floorplan=hashes["floorplan.odb"],buffers_added=int(added),
                affected_nets=int(changed),resized_instances=int(sizes),
                cts={k:dict(sinks=int(m),depth=list(map(int,d))) for k,m,d in zip(nets,sinks,depths)},
                placement_estimates=slack(first),reloaded_estimates=slack(second),
                warnings=Counter(re.findall(r"^\[WARNING ([^\]]+)\]",first,re.M)),
                sha256={f:file_hash(cts/f) for k in ("placed","sized","legal","post_cts") for f in (k+".odb",k+".sdc")})


if __name__=="__main__":
    print(json.dumps(check(*[Path(p).resolve() for p in sys.argv[1:]]),indent=2))
