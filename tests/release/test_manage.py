import sys
from pathlib import Path
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts/release'))
from manage import next_config

class VersionTests(unittest.TestCase):
    def test_preserves_update_identity_and_increments_build(self):
        old = {'version': '2.0.0', 'build': 20000, 'public_key': 'unchanged', 'feed_base_url': 'unchanged'}
        new = next_config(old, '2.1.0')
        self.assertEqual(new, dict(old, version='2.1.0', build=20001))
        self.assertEqual(old['version'], '2.0.0')

    def test_rejects_reused_decreasing_or_malformed_versions(self):
        old = {'version': '2.0.0', 'build': 20000}
        for value in ('2.0.0', '1.9.9', '2.01.0', '2.0', '../x', '2.0.1-beta'):
            with self.subTest(value=value), self.assertRaises(ValueError): next_config(old, value)
        for build in (20000, 1, True):
            with self.subTest(build=build), self.assertRaises(ValueError): next_config(old, '2.0.1', build)
