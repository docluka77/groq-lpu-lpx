#!/usr/bin/env bash
# Check the exact signed-left helper in the reviewed C trial.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
w=$(realpath -m "${1:?fresh signed-left output}")
cd "$REPO"
dot=rtl/groq_mxfp8_nvfp4_dot_engine.sv
echo "bcbaa0796755eb3771f960588be7021b2766e9c9e2e88cc5fd24b94022fc37b2  $dot" | sha256sum -c -
taskset -pc "$OR_CPUS" $$
mkdir "$w" "$w/tmp";cp "$dot" "$w/candidate.sv";cd "$w"
export TMPDIR="$w/tmp" TMP="$w/tmp" TEMP="$w/tmp"
{ hostname;date -u;uptime;taskset -pc $$;ps -p $$ -o pid,pgid,lstart;yosys -V; } >host.log
python3 -B - <<'PY'
from pathlib import Path
s=Path('candidate.sv').read_text()
k='  function automatic logic signed [24:0] '
a=s[s.index(k+'signed_lane('):s.index(k+'fp8_term(')]
assert a.count('endfunction')==2
p="""module left_c(input logic negative, input logic [7:0] product, input logic [5:0] amount, output logic bad, unsafe);
""" + a + """
wire signed [31:0] ref_mag = $signed({24'd0,product}) <<< amount;
wire signed [31:0] expected = negative ? -ref_mag : ref_mag;
wire signed [31:0] got = 32'(signed_left(negative, product, amount));
assign bad = (amount <= 16) && (got != expected);
assign unsafe = (amount == 17) && (got != expected);
endmodule
"""
Path('left_c.sv').write_text(p)
PY
cat > left_c.ys <<'YS'
read_slang --single-unit -DSYNTHESIS --top left_c left_c.sv
prep -top left_c -flatten
opt -full
check -assert
sat -verify -prove bad 0
sat -falsify -prove unsafe 0 -show-inputs
YS
cat > tb.sv <<'SV'
module tb;
 logic neg;
 logic [7:0] p;
 logic [5:0] sh;
 logic bad, unsafe;
 left_c u(neg,p,sh,bad,unsafe);
 int count=0;
 task automatic check;
   logic signed [24:0] orig;
   #1;
   orig = u.signed_lane(neg, {16'd0,p} << sh);
   if (orig !== u.signed_left(neg,p,sh)) $fatal(1, "mismatch n=%b prod=%b shift=%b",neg,p,sh);
   count++;
 endtask
 initial begin
   for(int a=0;a<17;a++) for(int b=0;b<512;b++) begin
     {neg,p}=9'(b); sh=6'(a);
     check();
     if (bad !== 1'b0) $fatal(1,"bad numeric value");
     for(int k=0;k<15;k++)for(int x=0;x<2;x++)begin
       logic [14:0] word;
       word = {9'(b),6'(a)};
       word[k] = x ? 1'bx : 1'bz;
       {neg,p,sh}=word;
       check();
     end
   end
   $display("SIGNED_LEFT_PASS total=%0d binary=%0d xz=%0d", count, 17*512, count-17*512);$finish;
 end
endmodule
SV
sha256sum *.sv left_c.ys >inputs.sha256
yosys -m slang -s left_c.ys >sat.log 2>&1
grep -F 'SAT proof finished - no model found: SUCCESS' sat.log
grep -F 'SAT proof finished - model found: FAIL' sat.log;tail -10 sat.log |cut -c1-124
taskset -c "$OR_CPUS" vcs -sverilog -full64 -timescale=1ns/1ps left_c.sv tb.sv -top tb -o simv >vcs.log 2>&1
./simv >run.log 2>&1
grep '^SIGNED_LEFT_PASS total=269824 binary=8704 xz=261120' run.log
sha256sum --quiet -c inputs.sha256;sha256sum host.log inputs.sha256 sat.log vcs.log run.log >reports.sha256;date -u
