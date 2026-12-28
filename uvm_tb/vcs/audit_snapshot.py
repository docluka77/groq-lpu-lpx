"""Reconcile archived run.py tables and VCS logs with a frozen manifest set."""
import argparse
from collections import Counter
import csv
from hashlib import sha256
import json
from pathlib import Path
import re
import shlex
import subprocess

REPO = Path(__file__).resolve().parents[2]


# These four benches report scoreboard errors followed by a fatal summary.
# The LPX and VXM/NIM interfaces corrupt several outputs in one injection.
INJECTIONS = {
    ('high_intensity_cross_ref', 'SXM_MISMATCH'):
        ({'SXM_MISMATCH'}, 'UVM_HIGH_INTENSITY_FAIL'),
    ('vxm_arithmetic', 'VXM_VALUE'): ({'VXM_VALUE'}, 'VXM_SUMMARY'),
    ('vxm_nim', 'VXM_MISMATCH'): ({'VXM_MISMATCH', 'NIM_MISMATCH'}, 'UVM_VXM_NIM_FAIL'),
    ('lpx_mxfp8_dma', 'DOT_MISMATCH'):
        ({'DOT_MISMATCH', 'PCS_MISMATCH', 'DMA_MISMATCH'}, 'UVM_LPX_MXFP8_DMA_FAIL'),
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read_manifests(commit):
    require(re.fullmatch(r'[0-9a-f]{40}', commit), 'supply a full manifest commit')

    def git(*args):
        return subprocess.check_output(['git', *args], cwd=REPO).decode()

    files = set(git('ls-tree', '-r', '--name-only', commit, 'uvm_tb/vcs').splitlines())
    suites = {}
    for path in sorted(files):
        match = re.fullmatch(r'uvm_tb/vcs/(\w+)/tests.tsv', path)
        if not match:
            continue
        directory = path.rsplit('/', 1)[0]

        def read(name):
            return git('show', f'{commit}:{directory}/{name}')

        tag = (read('pass_tag.txt').strip() if directory + '/pass_tag.txt' in files
               else 'NEW_UVM_PASS')
        manifest = read('tests.tsv')
        rows = [r for r in csv.reader(manifest.splitlines(), delimiter='\t')
                if r and not r[0].startswith('#')]
        require(rows and tag, f'empty manifest or tag in {directory}')
        suites[match[1]] = (rows, tag, directory + '/dpi.txt' in files,
                            sha256(manifest.encode()).hexdigest())
    require(suites, 'no suites in manifest revision')
    return suites


def check_log(text, build, row, tag, dpi):
    test, seed = row[:2]
    flags = shlex.split(row[2]) if len(row) >= 3 else []
    args = [str(build / 'simv'), '+UVM_TESTNAME=' + test, '+ntb_random_seed=' + seed,
            '+UVM_VERBOSITY=UVM_LOW'] + [s.replace('{work}', str(build)) for s in flags]
    if dpi:
        args += ['-sv_root', str(build), '-sv_lib', 'libreference']
    require(shlex.split(text.partition('\n')[0]) == args, 'case command differs')
    require(not re.search(r'^(?:Received SIG|Error-|Fatal-|Assertion .*?\bfailed\b)',
                          text, re.I | re.M), 'abnormal simulator termination or error')
    counts = []
    for severity in ('ERROR', 'FATAL'):
        matches = re.findall(r'^UVM_' + severity + r'\s*:\s*(\d+)\s*$', text, re.M)
        require(len(matches) == 1, 'missing or duplicated UVM summary')
        counts.append(int(matches[0]))
    failures = re.findall(r'^UVM_(ERROR|FATAL) [^\n]*?\[([^\]\n]+)\]', text, re.M)
    errors = Counter(tag for level, tag in failures if level == 'ERROR')
    fatals = [tag for level, tag in failures if level == 'FATAL']
    require(counts == [sum(errors.values()), len(fatals)], 'UVM summary differs from events')
    if len(row) >= 5 and row[3] == 'EXPECTED_FAIL':
        expected, fatal = INJECTIONS.get((build.name, row[4]), (set(), row[4]))
        require(set(errors) == expected and fatals == [fatal] and failures[-1][0] == 'FATAL',
                'unexpected failure reason')
        return 'EXPECTED_FAIL', dict(errors=errors, fatal=fatal)
    passed = re.search(r'^UVM_INFO [^\n]*\[' + re.escape(tag) + r'\]', text, re.M)
    require(passed and not sum(counts) and not failures, 'missing pass or UVM errors')
    return 'PASS', {}


def audit_suite(folder, suite, manifest):
    rows, tag, dpi, digest = manifest
    with (folder / 'results.tsv').open() as handle:
        table = [r for r in csv.DictReader(handle, delimiter='\t') if r['suite'] == suite]
    require(len(rows) == len(table), f'{suite}: result count differs')
    build = folder / suite
    cases = []
    for index, (row, entry) in enumerate(zip(rows, table), 1):
        test, seed = row[:2]
        log = build / f'{index:02d}_{test}_{seed}' / 'sim.log'
        require((entry['test'], entry['seed'], entry['log']) == (test, seed, str(log))
                and log.resolve(strict=True) == log, f'wrong log path for {suite} #{index}')
        data = log.read_bytes()
        try:
            verdict, diagnostics = check_log(data.decode(), build, row, tag, dpi)
            require(verdict == entry['verdict'], 'runner verdict differs')
        except ValueError as error:
            raise ValueError(f'{suite} #{index}: {error}') from error
        cases.append(dict(index=index, test=test, seed=seed, verdict=verdict,
                          tag=row[4] if verdict == 'EXPECTED_FAIL' else tag,
                          log_sha256=sha256(data).hexdigest(), **diagnostics))
    return dict(manifest_sha256=digest, cases=cases)


def audit(root, spec):
    commit, runs = spec['manifest_commit'], spec['runs']
    manifests = read_manifests(commit)
    require(set(manifests) == set(runs), 'suite selection differs from frozen manifest set')
    suites = {}
    root = root.resolve(strict=True)
    for suite, manifest in manifests.items():
        folder = (root / runs[suite]).resolve(strict=True)
        require(folder == root or root in folder.parents, 'run outside archive')
        suites[suite] = audit_suite(folder, suite, manifest)
    counts = Counter(c['verdict'] for subset in suites.values() for c in subset['cases'])
    return dict(manifest_commit=commit, runs=runs, suite_count=len(suites),
                verdicts=counts, suites=suites)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path, help='original run root with absolute paths in logs')
    parser.add_argument('index', type=Path, help='JSON with manifest_commit and runs by suite')
    args = parser.parse_args()
    print(json.dumps(audit(args.root, json.loads(args.index.read_text())), indent=2))
