"""Stage only weights, program images and token IDs. The oracle runs after VCS."""
import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
from compiler.groq_full_layer import PROMPT, ALT
from compiler.groq_model_compiler import compile_stories260k_layers

if __name__ == "__main__":
    out = Path(sys.argv[1])
    for name, text in (("story", PROMPT), ("alternate", ALT)):
        compile_stories260k_layers(out / name, Path(os.environ["STORIES_MODEL"]), text)
