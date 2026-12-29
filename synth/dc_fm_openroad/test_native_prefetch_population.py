"""Replay the old proof and ensure stale or misnamed pairs cannot certify the new ICU."""
from pathlib import Path
import sys

from native_arithmetic import KIND, PAIR, verify_population
from native_bank_receipt import require
from native_hierarchy_proof import receipt
from native_prefetch_population import population, PREFIX, unused


def test(prior, current):
    expected = population(prior,current)
    dead=unused(current/"outer.v")
    require(len(dead)==852 and all(expected[n]=="cell" for n in dead),"unconsumed issue bits")
    expected={k:v for k,v in expected.items() if k not in dead}
    old = {n:KIND[t] for t,n,_,_ in PAIR.findall((prior/"passing.rpt").read_text()) if t!="Cut"}
    replay = verify_population(prior,old)
    require(replay["outer_proven"] and replay["matched"]==93933 and
            replay["counts"]==receipt("arithmetic_fm")["counts"],"prior regression")
    corrupt=old.copy()
    key=next(k for k in old if k.startswith(PREFIX+"icu/"))
    corrupt[key+"__changed"]=corrupt.pop(key)
    for points, msg in ((expected,"match total"),(corrupt,"wrong original pair "+key)):
        try:
            verify_population(prior,points)
        except (ValueError, RuntimeError, AssertionError) as error:
            require(str(error)==msg, "unexpected rejection "+str(error))
        else:
            raise RuntimeError("population check escaped")
    print("PRIOR_REPLAY_PASS 93933 REJECTED stale renamed EXPECTED_NEW",len(expected)+7168)


if __name__=="__main__":
    test(*map(Path,sys.argv[1:]))
