import importlib
import json
import os
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts/release'))


@unittest.skipUnless(sys.platform == 'darwin', 'macOS keychain signing only')
class MacSigningTests(unittest.TestCase):
    def setUp(self):
        self.signer = importlib.import_module('sign_macos')

    def test_release_does_not_silently_replace_missing_identity_with_adhoc(self):
        with tempfile.TemporaryDirectory() as temp:
            with patch.object(self.signer, 'run') as run:
                with self.assertRaises(ValueError):
                    self.signer.sign(Path(temp) / 'app', Path(temp) / 'missing.json')
                run.assert_not_called()

    def test_different_certificate_is_rejected_before_keychain_access(self):
        with tempfile.TemporaryDirectory() as temp:
            settings = Path(temp) / 'config.json'
            settings.write_text(json.dumps({'identity': 'A' * 40}))
            with patch.object(self.signer, 'run') as run, \
                    patch.object(self.signer, 'config', return_value={'macos_community_certificate_sha1': 'B' * 40}):
                with self.assertRaisesRegex(ValueError, 'differs from the pinned'):
                    self.signer.sign(Path(temp) / 'app', settings)
                run.assert_not_called()

    def test_default_build_with_missing_identity_stops_before_compiling(self):
        root = Path(__file__).resolve().parents[2]
        with tempfile.TemporaryDirectory() as temp:
            env = dict(os.environ, MACOS_SIGNING_CONFIG=str(Path(temp) / 'missing.json'))
            result = subprocess.run(['bash', str(root / 'platforms/macos/build-swiftpm.sh')],
                                    env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('Persistent macOS signing identity missing', result.stderr)
            self.assertNotIn('[1/4]', result.stdout)

    def test_source_install_does_not_accept_external_packages_or_migration(self):
        installer = Path(__file__).resolve().parents[2] / 'platforms/macos/install-local.sh'
        for args in (['--from-source', 'other.app'], ['--from-source', '--migrate-signing'],
                     ['--migrate-signing', '--from-source']):
            with self.subTest(args=args):
                result = subprocess.run(['bash', str(installer), *args], capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('用法', result.stderr)
                self.assertNotIn('[1/4]', result.stdout)

    def test_move_signing_directory_and_detect_wrong_keychain(self):
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp).resolve()
            identity = 'A' * 40
            settings = folder / 'config.json'
            settings.write_text(json.dumps(dict(identity=identity, keychain='keys', password_file='password')))
            (folder / 'keys').touch()
            (folder / 'password').touch(mode=0o600)
            with patch.object(self.signer, 'pinned_identity', return_value=identity), \
                    patch.object(self.signer, 'run', return_value='1) ' + identity) as run:
                self.assertEqual(self.signer.signing_settings(settings),
                                 (identity, folder / 'keys', folder / 'password'))
                run.return_value = '1) ' + 'B' * 40
                with self.assertRaisesRegex(ValueError, 'missing from keychain'):
                    self.signer.signing_settings(settings)

    def test_verify_rejects_adhoc_wrong_bundle_wrong_certificate_and_build_constraints(self):
        identity = 'A' * 40
        expected = 'identifier "com.clipboardnotes.app" and certificate leaf = H"' + 'a' * 40 + '"'
        adhoc = 'cdhash H"' + 'c' * 40 + '"'
        for rule in (adhoc, expected.replace('.app"', '.dev"'), expected.replace('a' * 40, 'b' * 40),
                     expected + ' and ' + adhoc):
            with self.subTest(rule=rule), patch.object(self.signer, 'pinned_identity', return_value=identity), \
                    patch.object(self.signer, 'run', side_effect=['', 'designated => ' + rule]):
                with self.assertRaisesRegex(ValueError, 'fixed note-todo'):
                    self.signer.verify_community(Path('sample.app'))

    def test_verification_checks_both_declared_and_actual_certificate(self):
        identity = 'A' * 40
        expected = 'identifier "com.clipboardnotes.app" and certificate leaf = H"' + 'a' * 40 + '"'
        with patch.object(self.signer, 'pinned_identity', return_value=identity), \
                patch.object(self.signer, 'run', side_effect=[
                    '', 'designated => ' + expected, RuntimeError('leaf mismatch')]) as run:
            with self.assertRaisesRegex(RuntimeError, 'leaf mismatch'):
                self.signer.verify_community(Path('sample.app'))
            run.assert_called_with(['codesign', '--verify', '--strict', '-R', '=' + expected, 'sample.app'])

    def test_adhoc_distribution_requires_release_identity_and_signed_update_settings(self):
        data = self.signer.config()
        info = dict(CFBundleIdentifier=self.signer.BUNDLE_ID, CFBundleVersion=str(data['build']),
                    CFBundleShortVersionString=data['version'], SUPublicEDKey=data['public_key'],
                    SUEnableAutomaticChecks=True, SUVerifyUpdateBeforeExtraction=True,
                    SUFeedURL=data['feed_base_url'] + '/macos-arm64.xml')
        with tempfile.TemporaryDirectory() as temp, patch.object(self.signer, 'run') as run:
            app = Path(temp)
            path = app / 'Contents/Info.plist'
            path.parent.mkdir()
            run.return_value = 'Signature=adhoc\nIdentifier=com.clipboardnotes.app'
            path.write_bytes(plistlib.dumps(info))
            self.signer.verify_adhoc(app)
            for field, value in [('CFBundleIdentifier', 'com.clipboardnotes.dev'),
                                 ('SUFeedURL', ''), ('SUPublicEDKey', 'other'),
                                 ('SUVerifyUpdateBeforeExtraction', False),
                                 ('SUEnableAutomaticChecks', False), ('CFBundleVersion', '0')]:
                with self.subTest(field=field), self.assertRaises(ValueError):
                    path.write_bytes(plistlib.dumps({**info, field: value}))
                    self.signer.verify_adhoc(app)
            path.write_bytes(plistlib.dumps(info))
            run.return_value = 'Identifier=com.clipboardnotes.app'
            with self.assertRaisesRegex(ValueError, 'ad-hoc signature'):
                self.signer.verify_adhoc(app)

    def test_temporary_search_entry_removed_on_signing_failure_without_losing_other_changes(self):
        with tempfile.TemporaryDirectory() as temp:
            keychain = Path(temp) / 'community.keychain-db'
            state = ['/existing/login.keychain-db']

            def run(args):
                if '-s' in args:
                    state[:] = args[args.index('-s') + 1:]
                return '\n'.join('"' + path + '"' for path in state)

            with patch.object(self.signer, 'run', side_effect=run):
                with self.assertRaisesRegex(RuntimeError, 'signing failed'):
                    with self.signer.signing_search_path(keychain):
                        self.assertIn(str(keychain), state)
                        state.append('/new/unrelated.keychain-db')
                        raise RuntimeError('signing failed')
            self.assertEqual(state, ['/existing/login.keychain-db', '/new/unrelated.keychain-db'])

    def test_existing_keychain_search_entry_is_preserved(self):
        with tempfile.TemporaryDirectory() as temp:
            keychain = Path(temp) / 'community.keychain-db'
            with patch.object(self.signer, 'run', return_value='"' + str(keychain) + '"') as run:
                with self.signer.signing_search_path(keychain):
                    pass
            self.assertEqual(run.call_count, 1)


if __name__ == '__main__':
    unittest.main()
