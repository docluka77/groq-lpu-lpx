"""Build a clean combined profile and forbid partial or overlapping patches."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
from prepare import prepare,REPO


def combined(root):
    prepare(root)
    kv=Path(__file__).resolve().parents[1]/"kv_pipe"
    manifest=json.loads((kv/"sources.json").read_text())
    vx=json.loads((root/"profile.json").read_text())
    if manifest.keys() & vx.keys():
        raise RuntimeError("profile sources overlap")
    extra="uvm_tb/vcs/native_sram/tb_gate_kv.sv"
    (root/extra).parent.mkdir(exist_ok=True)
    (root/extra).write_bytes(subprocess.check_output(["git","show","HEAD:"+extra],cwd=REPO))
    def verify(files,field):
        for name,h in files.items():
            if sha256((root/name).read_bytes()).hexdigest()!=h[field]:
                raise RuntimeError("unexpected "+field+" contents of "+name)
    verify(manifest,"base")
    subprocess.run(["git","apply","--check","--unidiff-zero",str(kv/"schedule.patch")],cwd=root,check=True)
    subprocess.run(["git","apply","--unidiff-zero",str(kv/"schedule.patch")],cwd=root,check=True)
    verify(manifest,"profile")
    verify(vx,"profile")
    (root/"combined.json").write_text(json.dumps({**manifest,**vx},indent=2)+"\n")


if __name__=="__main__":
    combined(Path(sys.argv[1]).resolve())
