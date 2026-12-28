"""Trace the 512 payload feeds and classify KV check_setup exclusions."""
from pathlib import Path
from hashlib import sha256
import json
import re
import sys

from native_bank_receipt import digest, require, single


def check(root):
    netlist=(root/"routed_netlist.v").read_text()
    require(not re.search(r"\b(?:zero_|one_)\b", netlist), "unmaterialized literal")
    bufs = re.findall(r"^ +BUFx\w+_ASAP7_75t_R +(\S+) +\(\.A\(([^)]+)\),\s*\.Y\(([^)]+)\)\);",
                      netlist, re.M)
    parents = {q.strip():d.strip() for _, d, q in bufs}
    require(len(bufs) == len(parents), "multiple buffer drivers")

    def trace(net):
        seen=set()
        while net in parents:
            require(net not in seen, "buffer loop")
            seen.add(net)
            net=parents[net]
        return net

    feeds = {name:q.strip() for name, _, q in bufs if "kv_ecc_feed_" in name}
    require(len(feeds) == 512, "missing KV payload buffers")
    for stripe in range(4):
        for sub in range(2):
            for bit in range(64):
                name=fr"\stripe[{stripe}].mem/gen_secded[{sub}].u_secded/kv_ecc_feed_{bit}"
                require(trace(feeds[name]) == f"data_i[{128*stripe+64*sub+bit}]", name)
    ties = set(re.findall(r"^ +TIELOx1_ASAP7_75t_R +\S+ +\(\.L\((\w+)\)\);", netlist, re.M))
    macros = re.findall(r"^ +fakeram7_2048x39 +\\(\S+) +\((.*?)\);", netlist, re.M | re.S)
    base={f"stripe[{i}].mem/gen_banks[{b}].gen_sub_macro[{s}].u_sram_macro"
          for i in range(4) for b in range(4) for s in (0,1)}
    expected={b+"/gen_asap7_word.u_asap7_ram_"+half for b in base for half in ("lo","hi")}
    require(len(macros)==len(expected)==64 and {m for m,_ in macros}==expected, "KV topology")
    low=set()
    pins=set()
    for name,body in macros:
        for port,width,active in (("addr_in",11,7),("wd_in",39,33 if name.endswith("_hi") else 39)):
            nets=single(r"\."+port+r"\(\{([^}]+)\}\)",body).split(",")
            require(len(nets)==width,name)
            for bit,n in enumerate(reversed(nets)):
                net=trace(n.strip())
                if bit < active:
                    require(net not in ties, "tied functional bit")
                else:
                    require(net in ties and net not in low, "missing or shared padding tie")
                    low.add(net)
                    pins.add(f"{name}/{port}[{bit}]")
    lines=(root/"setup_coverage.rpt").read_text().strip().splitlines()
    paths={v.strip() for v in lines[1:]}
    require(lines[0]==f"Warning: There are {len(paths)} unconstrained endpoints." and
            len(paths)==len(lines)-1 and pins.issubset(paths) and len(pins)==448,"check_setup")
    # Do not grant an exception for the 19 D pins per SRAM wrapper.
    rest=paths-pins
    for key in base:
        d=[p for p in rest if p.startswith(key+"/") and p.endswith("/D")]
        require(len(d)==19, key)
    require(len(rest)==608, "other unconstrained endpoints")
    return dict(traced_data_inputs=len(feeds), macro_address_padding=256, macro_write_padding=192,
                distinct_low_drivers=len(low), uncovered_active_memory_pins=0,
                unconstrained_register_inputs=len(rest), unclassified_registers_sha256=
                sha256(("\n".join(sorted(rest))+"\n").encode()).hexdigest(),
                checked_files={f:digest(root/f) for f in ("setup_coverage.rpt","routed_netlist.v")})


if __name__ == "__main__":
    print(json.dumps(check(Path(sys.argv[1])), indent=2))
