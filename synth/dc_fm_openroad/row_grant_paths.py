"""Trace the worst reported IMEM and AXI FIFO launches to selected D pins."""
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from check_chip_groups import check, check_worst, read_points
from group_chip_slacks import registers, read_table, resolve, require, SCALE


def prepare(netlist, root):
    ref = json.loads((root / "groups.json").read_text())
    require(ref == check(root), "original summaries do not replay")
    require((root / "map.sdc").read_bytes() == Path("map.sdc").read_bytes(), "SDC changed")
    names = registers(netlist, ref["mapped_sha256"])
    # A global endpoint table shows only the winning launch for each endpoint.
    # Hold the binary read-pointer bit fixed to reveal masked paths as well.
    ptr = [(cell, label) for cell, label in names.items()
           if re.search(r"u_axis_bridge\.gen_async_cdc\.u_cdc_fifo\.rd_bin_(?:next|q) *\[2\]$", label)]
    require(len(ptr) == 1, "cannot uniquely identify the bit-2 FIFO read pointer")
    cell, signal = ptr[0]
    require(re.fullmatch(r"_\d+_", cell), "bad FIFO launch pin")
    result = {}
    for corner in ("tt", "ss"):
        rows, digest = read_table(root, corner, ref)
        groups = {}
        for slack, end, start in rows:
            launch = resolve(start, names, "QN")
            if "u_imem.gen_predecode.gen_fetch[" in launch and ".row_hit" in launch:
                prefix = ""
            elif "u_axis_bridge.gen_async_cdc.u_cdc_fifo.rd_bin_" in launch:
                # Includes Q labels and D-side aliases inferred by the register
                # resolver. The subsequent STA query always starts at that FF.
                prefix = "fifo_"
            else:
                continue
            capture = resolve(end, names, "D")
            buckets = ["any"]
            if capture == "unknown":
                buckets.append("unnamed")
            elif "bank_rdata" in capture:
                for side in ("w", "e"):
                    if ".u_mem_" + side + "." in capture:
                        buckets.append(side)
            for bucket in buckets:
                # read_table sorts by increasing slack, then endpoint and start.
                groups.setdefault(prefix + bucket, []).append((slack, end, start, launch, capture))
        require("any" in groups, "no IMEM row startpoint in the group report")
        for key, points in groups.items():
            value, end, start, launch, capture = points[0]
            require(re.fullmatch(r"_\d+_/QN", start) and re.fullmatch(r"_\d+_/D", end),
                    "unexpected pin syntax")
            result[corner + "_" + key] = dict(
                corner=corner, start=start, end=end, launch=launch, capture=capture,
                slack_ps=value / SCALE, endpoints=len(points), failing=sum(p[0] < 0 for p in points),
                negative_sum_ps=sum(min(0, p[0]) for p in points) / SCALE,
                endpoint_report_sha256=digest)
        result[corner + "_from_fifo2"] = dict(
            corner=corner, start=cell + "/QN", launch=signal, search="fixed_launch")
    Path("selection.json").write_text(json.dumps(result, indent=2) + "\n")
    with Path("targets.tcl").open("x") as f:
        for label, item in result.items():
            if item.get("search") == "fixed_launch":
                print("fifo_paths", item["corner"], cell, label, file=f)
                continue
            print("row_path", item["corner"], item["start"].split("/")[0], item["end"],
                  label + ".rpt", file=f)


def validate():
    raw = Path("sta.log").read_text()
    require(raw.splitlines().count("ROW_GRANT_STA_DONE") == 1 and
            not re.search(r"^Error[: ]", raw, re.M), "STA incomplete")
    results = json.loads(Path("selection.json").read_text())
    for label, item in results.items():
        text = Path(label + ".rpt").read_text()
        if item.get("search") == "fixed_launch":
            table = Path(label + "_endpoints.rpt")
            with table.open() as lines:
                points = read_points(lines)
            require({s for s, _ in points.values()} == {item["start"]}, "mixed FIFO starts")
            summary = check_worst(text, item["corner"], "core", "max", points)
            item.update(end=summary["end"] + "/D", slack_ps=summary["worst_ps"],
                        endpoints=summary["endpoints"], failing=summary["violating"],
                        negative_sum_ps=summary["negative_sum_ps"],
                        endpoint_report_sha256=sha256(table.read_bytes()).hexdigest())
        else:
            summary = check_worst(text, item["corner"], "core", "max",
                                  {item["end"]: (item["start"], item["slack_ps"])})
        require(summary["start"] + "/QN" == item["start"] and
                summary["end"] + "/D" == item["end"], "path terminal mismatch")
        nets = re.findall(r"^[ \t]*([^\r\n]+?) \(net\)[ \t]*$", text, re.M)
        # Store the exact ordered list. No inference of a DMA path if a
        # signal was optimized out or the worst path moved to another cone.
        item["nets"] = nets
        item["detail_sha256"] = sha256(text.encode()).hexdigest()
        item["detail_slack_ps"] = summary["worst_ps"]
        print(label, item["start"], item["end"], summary["worst_ps"],
              [n for n in nets if any(k in n for k in ("dma_", "sram_", "bank_addr"))][:12])
    Path("row_paths.json").write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    if len(sys.argv) == 3:
        prepare(Path(sys.argv[1]), Path(sys.argv[2]))
    elif sys.argv[1:] == ["--validate"]:
        validate()
    else:
        raise SystemExit("usage: row_grant_paths.py NETLIST GROUPS or --validate")
