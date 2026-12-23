"""Compare two VCS prog_cluster build trees using the compiler's issue contract."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'compiler'))
import groq_deterministic_compiler as compiler


def check(root, int8):
    command = (root / 'compile.log').read_text().splitlines()[0]
    if ('+define+GROQ_TEST_INT8_PRODUCT_REG' in command) != int8:
        raise ValueError('Wrong compile configuration')
    modes = json.loads((root / 'prepare_summary.json').read_text())['modes']
    programs = {}
    results = []
    for index, mode in enumerate(('dual_ii2', 'dual_ii2', 'dual_ii1', 'single_ii2',
                                  'ffn_swiglu_hwloop', 'full_transformer_layer'), 1):
        src = root / mode
        for name in ['imem_load.txt', 'sram_init.txt', 'expected_readback.txt']:
            if (src / name).stat().st_size == 0:
                raise ValueError('Empty ' + mode + '/' + name)
        if not list(src.glob('*.gasm')) or (mode == 'full_transformer_layer' and
                                          not (src / 'stories260k_l0_full.gbin').is_file()):
            raise ValueError('Program missing for ' + mode)
        for p in sorted(src.iterdir()):
            if p.suffix in ('.gasm', '.gbin', '.txt'):
                programs[str(p.relative_to(root))] = sha256(p.read_bytes()).hexdigest()
        folder = root / f'{index:02}_prog_test_{9100+index}'
        text = (folder / 'sim.log').read_text()
        for kind in ('ERROR', 'FATAL'):
            if not re.search(r'^UVM_' + kind + r'\s*:\s*0\s*$', text, re.M):
                raise ValueError('Incomplete or failed test ' + str(folder))
        [(cycles, reads, recovered)] = re.findall(
            r'\[NEW_UVM_PASS\] imem=\d+ sram=\d+ cycles=(\d+) readbacks=(\d+) crc_recovered=(\d+)', text)
        spec = modes[mode]
        if (int(cycles), int(reads)) != (spec['total_cycles'], spec['expected_commit_events']):
            raise ValueError('Schedule or scoreboard mismatch for ' + mode)
        results.append([mode, int(cycles), int(reads), int(recovered)])
    return programs, results


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('default', type=Path)
    parser.add_argument('int8', type=Path)
    args = parser.parse_args()
    for i in (compiler.SLICE_MXM_W, compiler.SLICE_MXM_E):
        if compiler.SLICE_PIPELINE_LATENCY[i] != 2:
            raise ValueError('MXM schedule has changed')
    data = check(args.default, False)
    if data != check(args.int8, True):
        raise ValueError('Generated programs or execution traces differ')
    print(json.dumps(dict(files=data[0], executions=data[1], mxm_latency=2), indent=2))
