# Third-party notices and experiment sources

## Architecture references

This independent study uses the architecture descriptions by Abts et al.
on [functional slicing](https://doi.org/10.1109/ISCA45697.2020.00023) and
[scheduled interconnect](https://doi.org/10.1145/3470496.3527405), and
[NVIDIA's overview of Groq 3 LPX](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/).
See the [literature audit](docs/LITERATURE_115_SOURCES_MASTER_AUDIT.md).
Groq and NVIDIA retain their respective names, marks and materials.

## Workloads and models

- The [model guide](docs/model/README.md) and [measurements](docs/model/measurements.md)
  describe the checkpoint-based experiments, including Stories260K and
  selected Qwen2.5-7B projections. Record the checkpoint revision and
  consult its provider's terms when using weights, tokenizers or extracts.
- The [eight-chip MLA/MoE generator](benchmarks/deepseek_mla_moe_8chip/gen_deepseek_mla_moe_golden.py)
  uses seeded NumPy inputs. The workload name describes the operation
  pattern. Cite the generator and seed when using those vectors.

## Simulation and physical design

[gen_asap7_sim_lib.py](gate_sim/gen_asap7_sim_lib.py) extracts cell functions
from an ASAP7 RVT Liberty file to generate the
[behavioral primitives](gate_sim/asap7_stdcell_sim_primitives.v).
The upstream notices below cover the platform and related cell library.
The recorded input filename alone does not identify the library revision.
Keep the corresponding notices for the actual views used in a new run.

The [project MIT license](LICENSE) grants rights to project code. External
checkpoints, process views, UVM, Verilator, OpenROAD and commercial EDA
tools remain subject to their own terms. The [gate simulation guide](gate_sim/README.md)
documents the role of the simulation files.

## ASAP7 upstream notices

The following BSD notices are reproduced for the ASAP7 platform and 7.5-track cell library. They apply to the corresponding upstream materials.

### [asap7](https://github.com/The-OpenROAD-Project/asap7/blob/main/LICENSE)

```text
BSD 3-Clause License

Copyright 2020 Lawrence T. Clark, Vinay Vashishtha, or Arizona State
University

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice,
this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
contributors may be used to endorse or promote products derived from this
software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE
LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.
```

### [asap7sc7p5t_28](https://github.com/The-OpenROAD-Project/asap7sc7p5t_28/blob/main/LICENSE)

```text
BSD 3-Clause License

Copyright 2022 Lawrence T. Clark, Vinay Vashishtha, or Arizona State
University

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice,
this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
contributors may be used to endorse or promote products derived from this
software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE
LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.
```
