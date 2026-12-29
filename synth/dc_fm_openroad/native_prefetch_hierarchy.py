"""Compose the refreshed outer proof with rechecked lower proofs without summing them."""
import json
from pathlib import Path
import re
import subprocess
import sys

from native_bank_receipt import require, digest
from native_hierarchy_proof import receipt, TOP
from native_prefetch_population import check


def compose(prior, old_outer, tiers, part, current):
    base=json.loads(prior.read_text())
    require(base==receipt("hierarchical_lec"),"different original proof boundaries")
    join=json.loads((tiers/"joined.json").read_text())
    imem=receipt("prefetch_lec")
    dc=receipt("prefetch_tiers")
    require(join==imem["structural_assembly"] and join["base"]==base["dc_sha256"] and
            join["netlist_sha256"]==digest(tiers/"groq_native_cluster_dc.v")==dc["assembly"] and
            join["retained_partitions"]==40 and join["expanded_sram"]==944,"assembly changed")
    for folder in (tiers,part,old_outer,current):
        subprocess.run(["sha256sum","--quiet","-c","inputs.sha256"],cwd=folder,check=True)
    require(digest(part/"fm.log")==imem["fm_sha256"] and imem["passing"]==29580,"IMEM proof")
    require(digest(old_outer/"fm.log")==base["proof_boundaries"][TOP]["log_sha256"],"wrong old outer")
    audit=check(old_outer,current)
    require(audit==json.loads((current/"verified.json").read_text()),"inconsistent new outer")
    log=(current/"fm.log").read_text()
    require(log.count("93426P/0U (100% Verification completed)")==1 and
            log.count("0(0) Unmatched reference(implementation) compare points")==1,
            "incomplete verification")
    evidence=dict(base["proof_boundaries"])
    evidence[TOP]=dict(passing=audit["matched"],log_sha256=audit["sha256"]["fm.log"])
    require(len(evidence)==10 and base["macro_instances"]["total"]==944,"bad composition")
    return dict(scope="registered-fetch native cluster, class.db, one-cycle KV",
                dc_sha256=dc["assembly"],definitions=dc["definitions"],host="rgsver/node02",
                tool="Formality X-2025.06",proof_boundaries=evidence,
                refreshed=TOP,rechecked_lower_boundaries=9,macro_instances=base["macro_instances"],
                separate_imem_sha256=imem["fm_sha256"],flat_proof=False,macro_internals=False,
                asap7_gate_proof=False,outer=audit)


if __name__=="__main__":
    print(json.dumps(compose(*map(Path,sys.argv[1:])),indent=2))
