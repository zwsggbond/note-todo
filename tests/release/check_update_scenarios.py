#!/usr/bin/env python3
"""Exercise real Sparkle discovery in isolated bundles against loopback fixtures.

No production defaults/database, Gitee assets, or signing keys are modified.
This tests discovery and preferences, not installation or notarization.
"""
import base64
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import uuid
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/release'))

UI_SOURCES = [ROOT / 'tests/release/SparkleModalCheck.swift',
              ROOT / 'platforms/macos/ClipboardNotesApp/Sources/ClipboardNotes/AppUpdater.swift']


def compile_check(sources, binary):
    subprocess.run(['swiftc', '-parse-as-library', *map(str, sources),
                    '-F', str(ROOT / 'platforms/vendor/sparkle'), '-framework', 'Sparkle',
                    '-Xlinker', '-rpath', '-Xlinker', '@executable_path/../Frameworks',
                    '-o', str(binary)], check=True)


class IsolatedUpdaterContractTests(unittest.TestCase):
    def test_ui_host_only_compiles_the_isolated_host_and_updater(self):
        self.assertEqual([source.name for source in UI_SOURCES],
                         ['SparkleModalCheck.swift', 'AppUpdater.swift'])

    def test_updater_does_not_require_main_panel_types_or_notification_extensions(self):
        source = UI_SOURCES[1].read_text()
        self.assertEqual(re.findall(r'^import (\w+)$', source, re.MULTILINE), ['AppKit', 'Sparkle'])
        code = re.sub(r'//[^\n]*|"(?:\\.|[^"\\])*"', '', source)
        self.assertNotRegex(code, r'\b(?:NotchPanel|AppSettings)\b|\.panelAlwaysOnTopSettingChanged\b',
                            'AppUpdater must compile without main-panel source files')

    def test_ui_host_compiles_without_main_panel_sources(self):
        if not (ROOT / 'platforms/vendor/sparkle/Sparkle.framework').is_dir():
            self.skipTest('Sparkle.framework is unavailable; static isolation contracts still run')
        if not shutil.which('swiftc'):
            self.skipTest('swiftc is unavailable')
        with tempfile.TemporaryDirectory(prefix='note-todo-updater-compile-') as temporary:
            compile_check(UI_SOURCES, Path(temporary) / 'FeedCheck')

class FixtureHandler(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

def main(ui=False):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    from cryptography.hazmat.primitives import serialization
    from appcast import make_feed

    with tempfile.TemporaryDirectory(prefix='clipboard-notes-sparkle-tests-') as temporary:
        folder = Path(temporary)
        served = folder / 'feeds'
        served.mkdir()
        server = ThreadingHTTPServer(('127.0.0.1', 0), partial(FixtureHandler, directory=str(served)))
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            data = json.loads((ROOT / 'scripts/release/config.json').read_text())
            key = Ed25519PrivateKey.generate()
            data['public_key'] = base64.b64encode(key.public_key().public_bytes(
                serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
            payload = served / 'fixture.zip'
            payload.write_bytes(b'only-version-discovery-no-installation')
            for name, offset in [('newer', 1), ('same', 0), ('older', -1)]:
                version = dict(data, build=data['build'] + offset)
                xml = make_feed(version, 'macos-arm64', payload,
                                'https://example.invalid/fixture.zip', key)
                (served / (name + '.xml')).write_bytes(xml)
            (served / 'empty.xml').write_bytes(make_feed(data, 'macos-arm64'))
            (served / 'broken.xml').write_bytes(b'<rss><channel>broken')
            binary = folder / 'FeedCheck'
            sources = [ROOT / 'tests/release/SparkleFeedCheck.swift']
            if ui:
                sources = UI_SOURCES
            compile_check(sources, binary)
            cases = [('empty', 'none'), ('newer', str(data['build'] + 1)),
                     ('same', 'none'), ('older', 'none'), ('broken', 'error'), ('missing', 'error')]
            if ui:
                cases = [('empty', 'none'), ('broken', 'error')]
            for scenario, expected in cases:
                app = folder / (scenario + '.app')
                contents = app / 'Contents'
                (contents / 'MacOS').mkdir(parents=True)
                (contents / 'Frameworks').mkdir()
                shutil.copy2(binary, contents / 'MacOS/FeedCheck')
                shutil.copytree(ROOT / 'platforms/vendor/sparkle/Sparkle.framework',
                                contents / 'Frameworks/Sparkle.framework', symlinks=True)
                identifier = 'com.clipboardnotes.feedcheck.' + uuid.uuid4().hex
                info = {'CFBundleIdentifier': identifier, 'CFBundleExecutable': 'FeedCheck',
                        'CFBundleName': 'FeedCheck', 'CFBundlePackageType': 'APPL',
                        'CFBundleVersion': str(data['build']), 'CFBundleShortVersionString': data['version'],
                        'SUFeedURL': 'http://127.0.0.1:' + str(server.server_port) + '/' + scenario + '.xml',
                        'SUPublicEDKey': data['public_key'], 'SUEnableAutomaticChecks': False,
                        'SUAutomaticallyUpdate': False, 'SUShowReleaseNotes': False,
                        'NSAppTransportSecurity': {'NSAllowsLocalNetworking': True}}
                (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
                subprocess.run(['codesign', '--force', '--deep', '--sign', '-', str(app)],
                               check=True, capture_output=True)
                print('Scenario:', scenario, flush=True)
                try:
                    subprocess.run([str(contents / 'MacOS/FeedCheck'), expected], check=True, timeout=40)
                finally:
                    subprocess.run(['defaults', 'delete', identifier], capture_output=True)
            print('PASS: empty-feed and invalid-feed modal UI scenarios' if ui
                  else 'PASS: all 6 Sparkle discovery scenarios')
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)

if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--ui', action='store_true', help='Test real modal windows using production AppUpdater')
    parser.add_argument('--source-contract', action='store_true', help='Check isolated updater source and compile when Sparkle is available')
    args = parser.parse_args()
    if args.source_contract:
        unittest.main(argv=[sys.argv[0]])
    else:
        main(ui=args.ui)
