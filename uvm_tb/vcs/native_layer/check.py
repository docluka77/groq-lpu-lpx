"""Keep the oracle shared with the pre-migration five-block path."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from full_layer_vliw.check import main

if __name__ == "__main__":
    main(Path(sys.argv[1]))
