"""A bad prime changes the head but preserves its shared GQA bank and KV bits."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys

build = Path(sys.argv[1]).resolve(strict=True)
case = Path(sys.argv[2]).resolve()
case.mkdir()
for name in ['banked.hex', 'linear.hex', 'tokens.hex']:
    shutil.copyfile(build/'story'/name, case/name)
records = (build/'story/full.hex').read_text().splitlines()
for index, line in enumerate(records):
    addr, data = [int(field, 16) for field in line.split()]
    if addr % 8 == 1 and data >> 132 & 15 == 1 and data >> 68 & 15 == 3:
        if (data >> 48) & 0xffffff != 0x300000:
            raise ValueError('first KV prime is not layer 0, position 0 and head 0')
        # Heads 0 and 1 intentionally read the same physical GQA bank.
        records[index] = f'{addr:05x} {data ^ (1 << 48):036x}'
        expected_pc = addr // 8 + 1
        break
else:
    raise RuntimeError('no KV prime')
(case/'full.hex').write_text('\n'.join(records)+'\n')
env = dict(os.environ, TMPDIR=str(case), TMP=str(case), TEMP=str(case))
with (case/'sim.log').open('w') as out:
    run = subprocess.run([str(build/'simv'), '+UVM_TESTNAME=full_test', '+ntb_random_seed=9715',
                          '+UVM_VERBOSITY=UVM_LOW', '+DIR='+str(case)],
                         cwd=case, env=env, stdout=out, stderr=subprocess.STDOUT, timeout=900)
s = (case/'sim.log').read_text()
hits = re.findall(r'^UVM_FATAL .*?\[DEVICE\] pc=(\d+) ', s, re.M)
if (run.returncode not in (0, 1) or hits != [str(expected_pc)] or 'NEW_UVM_PASS' in s or
        not re.search(r'^UVM_FATAL\s*:\s*1\s*$',s,re.M) or not re.search(r'^UVM_ERROR\s*:\s*0\s*$',s,re.M)):
    raise RuntimeError('expected a single device rejection at PC '+str(expected_pc))
print(f'KV_TAG_REJECT head=1 expected=0 bank=0 pc={expected_pc}')
