"""Fixed-source setup searches on an audited flat dual-corner TT/SS chip map.

The DOT cones end at the actual first-stage sum registers. FIFO queries
traverse the named west/east SRAM grants, so a different winning launch at
a memory endpoint cannot hide a slow read-pointer path.
"""
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from check_chip_groups import check
from group_chip_slacks import registers, require

FLOW = Path(__file__).resolve().parent
LABELS = ("scale", "stream", "skip", "fifo_w", "fifo_e", "fifo_error")


def targets(names):
    def collect(pattern):
        found = {}
        for cell, name in names.items():
            match = re.fullmatch(pattern, name)
            if match:
                bit = int(match[1])
                require(re.fullmatch(r"_\d+_", cell) and bit not in found, "ambiguous target")
                found[bit] = cell
        return found

    ptr = collect(r"(?:D|INV|QN):gen_axis_cdc_bridge\.u_axis_bridge\.gen_async_cdc\.u_cdc_fifo\.rd_bin_(?:next|q) ?\[(\d+)\]")
    dest = collect(r"D:gen_lpx_engines\.u_lpx_dot\.tree_sum_comb ?\[(\d+)\]")
    skip = [k for k, v in names.items() if v in ("INV:csr_dot_zero_skip_en", "QN:csr_dot_zero_skip_en")]
    require(sorted(ptr) == list(range(4)), "unexpected binary pointer")
    require(sorted(dest) in (list(range(32)), [*range(28), 31]), "unexpected sum bits")
    require(len(skip) == 1 and re.fullmatch(r"_\d+_", skip[0]), "unexpected skip control")
    return dict(ptr=[ptr[i] for i in range(3)], sums=[dest[i] + "/D" for i in sorted(dest)], skip=skip)


def tcl(selected):
    out = []
    for key, vals in selected.items():
        command = "get_pins" if key == "sums" else "get_cells"
        out.append(f"set {key} [{command} {{{' '.join(vals)}}}]")
        out.append(f'if {{[llength ${key}] != {len(vals)}}} {{error "missing {key}"}}')
    return "\n".join(out) + """
set scale [get_ports {dot_act_scale_i* dot_wt_scale_i*}]
set stream [get_ports {dot_act_stream_i* dot_wt_stream_i*}]
if {[llength $scale] != 16 || [llength $stream] != 256} {error "bad DOT ports"}
foreach c {tt ss} {
    report_checks -path_group core -path_delay max -corner $c -digits 4 > ${c}_core.rpt
    foreach name {scale stream skip} {
        report_checks -from [set $name] -to $sums -path_group core -path_delay max -corner $c -digits 4 -fields {input_pin net slew capacitance} -no_line_splits > ${c}_${name}.rpt
    }
    foreach {name net} {fifo_w dma_mem_w_wr_en fifo_e dma_mem_e_wr_en fifo_error dma_parity_err} {
        set via [get_nets $net]
        if {[llength $via] != 1} {error "missing $net"}
        report_checks -from $ptr -through $via -path_group core -path_delay max -corner $c -digits 4 -fields {input_pin net slew capacitance} -no_line_splits > ${c}_${name}.rpt
    }
}
puts "DOT_DMA_DONE"
exit
"""


def parse(text, corner):
    def one(pattern):
        matches = re.findall(pattern, text, re.M)
        require(len(matches) == 1, "expected one path per search: " + pattern)
        return matches[0]
    require(one(r"^Path Group: (\S+)") == "core" and one(r"^Path Type: (\S+)") == "max"
            and one(r"^Corner: (\S+)") == corner, "wrong timing group or corner")
    return dict(start=one(r"^Startpoint: (\S+)"), end=one(r"^Endpoint: (\S+)"),
                slack_ps=float(one(r"^\s*([\d.-]+)\s+slack \((?:MET|VIOLATED)\)")))


def digest(p):
    return sha256(p.read_bytes()).hexdigest()


def run(net, groups, folder):
    net, groups, folder = net.resolve(), groups.resolve(), folder.resolve()
    group = check(groups)
    require(json.loads((groups / "groups.json").read_text()) == group, "stale summary")
    names = registers(net, group["mapped_sha256"])
    selected = targets(names)
    lib = Path(os.environ["ASAP7_PDK"]).resolve() / "lib_unpacked"
    libs = {p.name: digest(p) for c in ("TT", "SS") for p in lib.glob(f"*_RVT_{c}_nldm*.lib")}
    require(len(libs) == 10 and all(group["inputs"][k] == v for k, v in libs.items()), "Liberty drift")
    folder.mkdir()
    (folder / "map.sdc").write_bytes((groups / "map.sdc").read_bytes())
    setup = (FLOW / "chip_group_sta.tcl").read_text().partition("read_sdc map.sdc")
    require(setup[1], "corner setup changed")
    (folder / "probe.tcl").write_text(setup[0] + setup[1] + "\n" + tcl(selected))
    env = dict(os.environ, OR_ASAP7_PDK=str(lib.parent), OR_NETLIST=str(net))
    with (folder / "sta.log").open("x") as log:
        subprocess.run(["sta", "-no_init", "-threads", "1", "-exit", "probe.tcl"], cwd=folder,
                       env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    text = (folder / "sta.log").read_text()
    require(text.splitlines().count("DOT_DMA_DONE") == 1 and not re.search(r"^Error[: ]", text, re.M),
            "incomplete STA")
    result = dict(mapped_sha256=group["mapped_sha256"], targets=selected, libraries=libs)
    for c in ("tt", "ss"):
        row = {k: parse((folder / f"{c}_{k}.rpt").read_text(), c) for k in ("core", *LABELS)}
        require(row["core"]["slack_ps"] == group[c]["core_max"]["worst_ps"], "core WNS changed")
        for k in LABELS:
            start, end = row[k]["start"], row[k]["end"]
            if k.startswith("fifo"):
                require(start in selected["ptr"], "unexpected pointer")
            else:
                require(end + "/D" in selected["sums"], "unexpected DOT capture")
                if k == "skip":
                    require(start in selected["skip"], "unexpected skip source")
                else:
                    require(re.fullmatch(r"dot_(act|wt)_" + k + r"_i\[\d+\]", start), "wrong DOT port")
        result[c] = row
    result["sha256"] = {p.name: digest(p) for p in sorted(folder.iterdir())}
    (folder / "paths.json").write_text(json.dumps(result, indent=2) + "\n")
    for c in ("tt", "ss"):
        print(c, {k: v["slack_ps"] for k, v in result[c].items()})


if __name__ == "__main__":
    run(*map(Path, sys.argv[1:]))
