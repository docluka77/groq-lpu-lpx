"""Negative controls for the VCS archive audit."""
from pathlib import Path
from tempfile import TemporaryDirectory
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from audit_snapshot import audit, audit_suite, check_log

BUILD = Path('/run/vxm_nim')
FLAGS = '+INJECT_DUT_BUG'
NEGATIVE = ['vxm_nim_test', '3291', FLAGS, 'EXPECTED_FAIL', 'VXM_MISMATCH']
CMD = '/run/vxm_nim/simv +UVM_TESTNAME=vxm_nim_test +ntb_random_seed=3291 +UVM_VERBOSITY=UVM_LOW'
POS = CMD + '\nUVM_INFO @ 5: reporter [DONE] ok\nUVM_ERROR : 0\nUVM_FATAL : 0\n'
NEG = CMD + ' ' + FLAGS + '''
UVM_ERROR @ 1: reporter [VXM_MISMATCH] x
UVM_ERROR @ 2: reporter [NIM_MISMATCH] y
UVM_FATAL @ 3: reporter [UVM_VXM_NIM_FAIL] z
UVM_ERROR : 2
UVM_FATAL : 1
'''


class SnapshotTest(unittest.TestCase):
    def test_resolved_archive_boundary(self):
        with TemporaryDirectory() as td, patch("audit_snapshot.read_manifests", return_value={"s": ()}), \
                patch("audit_snapshot.audit_suite", return_value={"cases": []}) as read_case:
            base = Path(td).resolve()
            root = base / "archive"
            (root / "runs").mkdir(parents=True)
            sibling = base / "archive-other"
            sibling.mkdir()
            (root / "link").symlink_to(sibling, target_is_directory=True)
            for name in (".", "runs", "../archive/runs"):
                result = audit(root, {"manifest_commit": "index", "runs": {"s": name}})
                self.assertEqual(result["suite_count"], 1)
            for name in ("..", "../archive-other", "link", str(sibling)):
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, "outside archive"):
                    audit(root, {"manifest_commit": "index", "runs": {"s": name}})
            self.assertEqual(read_case.call_count, 3)

    def test_multiblock_injection(self):
        verdict, report = check_log(NEG, BUILD, NEGATIVE, 'DONE', False)
        self.assertEqual(verdict, 'EXPECTED_FAIL')
        self.assertEqual(report['errors'], {'VXM_MISMATCH': 1, 'NIM_MISMATCH': 1})

    def test_reject_extra_missing_wrong_and_unaccounted_errors(self):
        for bad in (NEG.replace('NIM_MISMATCH', 'UNRELATED'), NEG.replace('VXM_MISMATCH', 'NIM_MISMATCH'),
                    NEG.replace('UVM_VXM_NIM_FAIL', 'OTHER'), NEG.replace('ERROR : 2', 'ERROR : 1'),
                    NEG.replace(FLAGS, '+DIFFERENT'), NEG + 'Received SIGHUP\n',
                    NEG.replace('UVM_FATAL @', 'UVM_ERROR @ 2: [EXTRA]\nUVM_FATAL @')
                       .replace('ERROR : 2', 'ERROR : 3')):
            with self.subTest(text=bad), self.assertRaises(ValueError):
                check_log(bad, BUILD, NEGATIVE, 'DONE', False)

    def test_pass_requires_exact_command_and_unique_clean_summary(self):
        self.assertEqual(check_log(POS, BUILD, NEGATIVE[:2], 'DONE', False)[0], 'PASS')
        for bad in (POS.replace('DONE', 'BAD'), POS.replace('3291', '3292'), POS + 'UVM_FATAL : 0\n',
                    POS.replace('FATAL : 0', 'FATAL : 1'), POS + 'Assertion x failed\n'):
            with self.subTest(text=bad), self.assertRaises(ValueError):
                check_log(bad, BUILD, NEGATIVE[:2], 'DONE', False)

    def test_same_seed_requires_distinct_logs(self):
        with TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            table = root / 'results.tsv'
            lines = ['suite\ttest\tseed\tverdict\tlog']
            for i, (text, result) in enumerate(((POS, 'PASS'), (NEG, 'EXPECTED_FAIL')), 1):
                log = root / 'vxm_nim' / f'{i:02d}_vxm_nim_test_3291' / 'sim.log'
                log.parent.mkdir(parents=True)
                log.write_text(text.replace('/run/', str(root) + '/'))
                lines.append(f'vxm_nim\tvxm_nim_test\t3291\t{result}\t{log}')
            manifest = ([NEGATIVE[:2], NEGATIVE], 'DONE', False, 'hash')
            table.write_text('\n'.join(lines))
            self.assertEqual(len(audit_suite(root, 'vxm_nim', manifest)['cases']), 2)
            for bad in (lines[:-1], lines + lines[-1:], [*lines[:2], lines[2].replace('02_', '01_')],
                        [lines[0], lines[1].replace('PASS', 'FAIL'), lines[2]]):
                table.write_text('\n'.join(bad))
                with self.assertRaises(ValueError):
                    audit_suite(root, 'vxm_nim', manifest)


if __name__ == '__main__':
    unittest.main()
