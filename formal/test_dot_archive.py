"""Check the scope of the archived two-part DOT Yosys log without writing reports."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from verify_all_marathon_artifacts import ROOT, _dot_archive_complete


class DotArchive(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = (ROOT / 'formal/formal_mxfp8_nvfp4_gate_equiv.log').read_text()

    def test_archive(self):
        self.assertTrue(_dot_archive_complete(self.text))

    def test_missing_or_changed_evidence(self):
        for marker in ('Equivalence successfully proven!', 'Found 1723 $equiv',
                       '1723 are proven and 0 are unproven', 'miter_dot_asap7',
                       'SAT proof finished - no model found: SUCCESS!', 'End of script.',
                       'Setting up time step 3:', 'Import proof for assert: $auto$miter.cc:',
                       r"\in_rst_n = 1'0", r"\in_mode_i = 3'011",
                       r"\in_act_scale_e8m0_i = 8'01111111", r"\in_wt_scale_e8m0_i = 8'01111111"):
            with self.subTest(missing=marker):
                self.assertIn(marker, self.text)
                self.assertFalse(_dot_archive_complete(self.text.replace(marker, 'REMOVED')))
        self.assertFalse(_dot_archive_complete(self.text.replace(
            r'Parameter \P_LANES = 1', r'Parameter \P_LANES = 2', 1)))

    def test_ambiguous_records(self):
        for extra in ('ERROR: aborted', 'SAT proof finished - model found: FAIL!', 'End of script.',
                      'Import proof for assert:', 'Import set-constraint for this timestep:',
                      'Equivalence successfully proven!', 'Setting up time step 4:',
                      'SAT proof finished - no model found: SUCCESS!'):
            with self.subTest(extra=extra):
                self.assertFalse(_dot_archive_complete(self.text + '\n' + extra))


if __name__ == '__main__':
    unittest.main()
