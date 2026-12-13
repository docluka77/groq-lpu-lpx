"""Recompile the rolling pool for a 1-user denominator on the same vectors."""
import os
from pathlib import Path
import shlex
import subprocess
import sys
import json

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from decode_steady.check import audit

root=Path(sys.argv[1]).resolve(strict=True)
out=Path(sys.argv[2]).resolve()
out.mkdir()
template=shlex.split((root/'compile.log').read_text().splitlines()[0])
if template[0]!='vcs' or '+define+ROLLING_TEST' not in template:
    raise ValueError('expected rolling VCS build')
# Resolve source paths from this checkout, not the recorded command.
from run import sources
suite=Path(__file__).resolve().parent
cmd=['vcs','-full64','-sverilog','-timescale=1ns/1ps','-ntb_opts','uvm-1.2',
     '-cc',os.environ.get('VCS_CC','gcc'),'-cpp',os.environ.get('VCS_CXX','g++'),
     '-top','batch_top','-o',str(out/'simv'),'+define+ROLLING_TEST',*sources(suite/'sources.f')]
with (out/'compile.log').open('w') as log:
    subprocess.run(cmd,cwd=out,stdout=log,stderr=subprocess.STDOUT,timeout=500,check=True)
logfile=out/'sim.log'
with logfile.open('w') as log:
    subprocess.run([str(out/'simv'),'+UVM_TESTNAME=batch_test','+ntb_random_seed=8940',
                    '+UVM_VERBOSITY=UVM_LOW','+DIR='+str(root),'+USERS=1','+STEPS=32','+CLEAN'],
                   cwd=out,stdout=log,stderr=subprocess.STDOUT,timeout=3600,check=True)
result=audit(root,8940,1,32,path=logfile)
(out/'single.json').write_text(json.dumps(result,indent=2)+'\n')
print('SINGLE_OK',result['token_gap'])
