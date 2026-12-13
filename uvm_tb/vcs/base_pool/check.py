from pathlib import Path
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from tail_pool.check import check
check(Path(sys.argv[1]),False)
