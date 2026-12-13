"""Check the generated slots against a supplied pre-scheduler RTL source."""
from pathlib import Path
import re,sys,subprocess
from schedule import RTL,emit

def grid(rtl):
    match=re.search(r'    wire grid=(.*?);',rtl,re.S)
    if not match:raise ValueError("grid missing")
    return match.group(1),rtl[:match.start()]+rtl[match.end():]

before,base=grid(Path(sys.argv[1]).read_text())
block=emit()
text=RTL.read_text()
if text.count(block)!=1:raise ValueError("stale schedule")
fields=dict(re.findall(r'localparam int (\w+)=(\d+);',block))
new=text.replace(block,'    localparam int READBACK='+fields.pop('READBACK')+';')
for name,value in fields.items():
    new=re.sub(r'\b'+name+r'\b',value,new)
after,new=grid(new)
if base!=new:raise ValueError("non-schedule source delta")
with Path(sys.argv[2]).open('x') as out:
    out.write(f"""module compare(input [15:0] tick,input FAST,output bad);
    wire old_grid={before};
    wire new_grid={after};
    assign bad=old_grid!=new_grid;
endmodule
""")
subprocess.run(['yosys','-p','read_verilog -sv '+str(Path(sys.argv[2]).resolve())+
                '; prep -top compare; sat -prove bad 0 -verify -show-ports'],check=True)
print('SAME_AFTER_SUBSTITUTION_AND_GRID_PROOF')
