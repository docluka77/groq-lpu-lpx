"""Preserve every constant divider instance, reuse only its module definition."""
from pathlib import Path
from hashlib import sha256
import json
import re

def require(value,msg):
    if not value:
        raise ValueError(msg)

def factor(root):
    file=root/'g01/in.il'
    data=file.read_text()
    meta=json.loads((root/'parts.json').read_text())
    top=meta['groups']['g01']
    name=r'\groq_native_div_const'
    require(top['definitions']==[r'\groq_native_cluster'] and name not in data, 'top')
    require(top['sha256']==sha256(data.encode()).hexdigest(),"hash")
    fixed=r"""    parameter \A_SIGNED 1
    parameter \A_WIDTH 64
    parameter \B_SIGNED 1
    parameter \B_WIDTH 32
    parameter \Y_WIDTH 64
"""
    divisor=r'    connect \B 2130706432'+'\n'
    pattern=re.compile(r"^  cell \$div (\S+)\n"+re.escape(fixed)+r"(    connect \\A .+\n)"+re.escape(divisor)+r"(    connect \\Y .+\n)  end\n",re.M)
    def call(m):
        return f"  cell {name} {m[1]}\n"+m[2]+m[3]+"  end\n"
    body,count=pattern.subn(call,data)
    require(count==32 and "  cell $div " not in body,"incomplete divider set")
    leaf=("module "+name+"\n  wire width 64 input 1 \\A\n  wire width 64 output 2 \\Y\n"
          "  cell $div \\div\n"+fixed+"    connect \\A \\A\n"+divisor+"    connect \\Y \\Y\n  end\nend\n")
    new=body+leaf
    # Expand the written cells back to the exact previous RTLIL operations.
    def expand(m):
        return "  cell $div "+m[1]+"\n"+fixed+m[2]+divisor+m[3]+"  end\n"
    nested=r"^  cell "+re.escape(name)+r" (\S+)\n(    connect \\A .+\n)(    connect \\Y .+\n)  end\n"
    require(re.sub(nested,expand,new[:-len(leaf)],flags=re.M)==data,"changed connections")
    file.write_text(new)
    top['definitions'].append(name)
    top['original_sha256']=top['sha256']
    top['sha256']=sha256(file.read_bytes()).hexdigest()
    meta.update(divider_instances=count)
    (root/'parts.json').write_text(json.dumps(meta,indent=2)+'\n')
    print('DIV_EXPANSION_IDENTICAL',count)

if __name__=="__main__":
    factor(Path.cwd())
