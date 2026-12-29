"""Require pin connectivity before publishing the native timing and limit reports."""
import json
from pathlib import Path
import sys

from native_bank_grt import file_hash, record, require


def test(pdk, checked, *bad):
    expected = json.loads((Path(__file__).resolve().parents[2]/"docs/native_imem_branch.json").read_text())
    result = record(checked,pdk,slot_parent=True)
    for k in ("paths","overflow","electrical","wirelength_um","warnings","period_ns"):
        require(result[k]==expected[k],"stale positive control "+k)
    require(result["sha256"]["openroad.log"]==expected["sha256"]["openroad.log"],"wrong log")
    require(len(bad)>0, "missing negative control")
    rejected=[]
    for route in bad:
        path=route/"openroad.log"
        log=path.read_text()
        require("OPENROAD_DONE top=groq_native_imem" in log and "Missing route to pin" in log,
                "not a completed missing-pin example")
        try:
            record(route,pdk,slot_parent=True)
        except ValueError as err:
            if "missing pin route" not in str(err):
                raise
        else:
            raise AssertionError("disconnected data accepted")
        rejected.append(dict(log_sha256=file_hash(path),
                             printed_pin_warnings=log.count("[WARNING GRT-0026] Missing route to pin"),
                             suppressed="message limit" in log.lower()))
    return dict(accepted=result["sha256"]["openroad.log"],rejected=rejected)


if __name__=="__main__":
    print(json.dumps(test(*map(Path,sys.argv[1:])),indent=2))
