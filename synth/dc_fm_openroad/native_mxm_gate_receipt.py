"""Read the gate and negative logs without treating a compile as a timed simulation."""
from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys

from native_bank_grt import file_hash, require
from native_cluster_rebind import read_doc


def audit(root, net):
    subprocess.run(["sha256sum","--quiet","-c","inputs.sha256"],cwd=root,check=True)
    hashes = {Path(f).name:v for v,f in (s.split(None,1)
              for s in (root/"inputs.sha256").read_text().splitlines())}
    require(hashes[net.name] == file_hash(net),"simulation input drift")
    for name,digest in read_doc("cluster_rebind")["models_sha256"].items():
        if not name.startswith("fakeram"):
            require(hashes[name]==digest,"different predictive model "+name)
    cc=(root/"compile.log").read_text()
    require("Version X-2025.06-SP1_Full64" in cc and "../simv up to date" in cc and
            "Error-" not in cc and "Error:" not in cc,"incomplete compilation")
    ports=re.findall(r'^  Port "(\w+)" declared as output in module "groq_native_mxm"',cc,re.M)
    require(len(ports)==len(set(ports))==cc.count("Lint-[PCTIO-L]"),"unclassified port")
    loads=re.findall(r'^Warning-\[TFIPC\].*\n.*\ngroq_native_mxm, "(\w+) (clkload\d+)\( \.A \((\S+)\)\);"',cc,re.M)
    require(len(loads)==len(set(loads))==cc.count("Warning-["),"other warning")
    sim=(root/"sim.log").read_text()
    bad=(root/"negative.log").read_text()
    require(sim.count("NATIVE_MXM_PASS checks=320 valid=180 bits=212160")==1 and
            not re.search(r"Fatal:|Error-|timing violation",sim,re.I), "bad gate replay")
    require(bad.count("Fatal:")==1 and "MXM_MISMATCH mode=0 n=18" in bad and "NATIVE_MXM_PASS" not in bad,
            "negative escaped")
    return dict(netlist_sha256=hashes[net.name], models="native_cluster_rebind.json TT logic models",
                sources={n:v for n,v in hashes.items() if n.endswith(".sv")},
                version="X-2025.06-SP1_Full64", cycles=320, valid=180, checked_bits=212160,
                negative="activation bit 0, mode 0, cycle 18 detected",
                period_ns=20, sdf=False, tfipc=len(loads), pctio_l=sorted(ports),
                lint=Counter(re.findall(r"^Lint-\[([^\]]+)\]",cc,re.M)),
                logs_sha256={k:file_hash(root/k) for k in ("compile.log","sim.log","negative.log")})


if __name__=="__main__":
    print(json.dumps(audit(*map(Path,sys.argv[1:])),indent=2))
