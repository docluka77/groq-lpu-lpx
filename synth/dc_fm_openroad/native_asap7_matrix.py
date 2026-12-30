"""Join two non-overlapping VCS runs after checking manifests and raw UVM reports."""
from collections import Counter
import csv
import json
from pathlib import Path
import re
import sys
from native_bank_grt import file_hash, require, single
from native_replay_audit import audit

TB=Path(__file__).resolve().parents[2]/"uvm_tb"/"vcs"


def check(native,others,model):
    baseline=audit(native,model,(native/"lint.log").read_text(),(native/"slang.log").read_text())
    require(baseline==json.loads((native/"audit.json").read_text()),"native audit drift")
    result={}
    for root,suites in ((native,("native_layer",)),(others,("chip_commercial","prog_cluster","linear_vliw"))):
        with (root/"results.tsv").open() as f:
            rows=list(csv.DictReader(f,delimiter="\t"))
        require({r["suite"] for r in rows}==set(suites),"suite set")
        for suite in suites:
            manifest=(TB/suite/"tests.tsv").read_text().splitlines()
            cases=[r for r in rows if r["suite"]==suite]
            require(len(cases)==len(manifest),"missing case")
            cc=root/suite/"compile.log"
            text=cc.read_text(errors="replace")
            cmd=text.splitlines()[0]
            require(all(v in cmd for v in ("+define+SYNTH_ASAP7_SRAM",str(model.resolve()),"uvm-1.2")) and
                    "Version X-2025.06-SP1_Full64" in text and
                    not re.search(r"^(?:Error|Fatal)[-:]",text,re.M),"compile "+suite)
            tests={}
            for i,(row,line) in enumerate(zip(cases,manifest),1):
                test,seed,_,*negative=line.split("\t")
                path=root/suite/f"{i:02}_{test}_{seed}"/"sim.log"
                require(path.resolve()==Path(row["log"]).resolve() and row["test"]==test and row["seed"]==seed,"run identity")
                sim=path.read_text(errors="replace")
                uvm={key:int(single(r"^UVM_"+key+r"\s*:\s*(\d+)\s*$",sim)) for key in ("ERROR","FATAL","WARNING")}
                require(not re.search(r"warning: ce_in=1|^(?:Error-|Fatal-|Assertion .*?\bfailed\b)",sim,re.M|re.I),
                        "simulation diagnostic "+seed)
                if negative:
                    verdict,tag=negative
                    require(verdict=="EXPECTED_FAIL" and uvm["ERROR"]+uvm["FATAL"]==1 and
                            re.search(r"^UVM_(?:ERROR|FATAL) [^\n]*\["+re.escape(tag)+r"\]",sim,re.M),seed)
                else:
                    verdict,tag="PASS","NEW_UVM_PASS"
                    require(uvm["ERROR"]+uvm["FATAL"]==0 and
                            re.search(r"^UVM_INFO [^\n]*\[NEW_UVM_PASS\]",sim,re.M),seed)
                require(verdict==row["verdict"] and seed not in tests,"unexpected outcome")
                tests[seed]=dict(verdict=verdict,tag=tag,uvm=uvm,sha256=file_hash(path))
            result[suite]=dict(cpus="21" if root==native else "38-39",tests=tests,
                               compile_warnings=len(re.findall(r"^Warning[-:]",text,re.M)),compile_sha256=file_hash(cc))
    totals=Counter(t["verdict"] for suite in result.values() for t in suite["tests"].values())
    require(totals==Counter(PASS=17,EXPECTED_FAIL=3),"matrix size")
    return dict(host="rgsver/node02",vcs=baseline["vcs"],uvm="1.2",jobs_per_run=1,
                sram_sha256=file_hash(model),exact_fixed_point_values=baseline["exact_fixed_point_values"],
                totals=totals,suites=result)


if __name__=="__main__":
    print(json.dumps(check(*map(Path,sys.argv[1:])),indent=2))
