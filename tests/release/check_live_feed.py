#!/usr/bin/env python3
"""Read-only Sparkle check of the configured live feed in an isolated bundle."""
import argparse
from pathlib import Path
import json
import plistlib
import shutil
import subprocess
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--host-build', help='Simulate an older build without installing it')
parser.add_argument('--expected-build', default='none')
args = parser.parse_args()
with tempfile.TemporaryDirectory(prefix='clipboard-notes-feed-check-') as temp:
    app = Path(temp) / 'FeedCheck.app'
    contents = app / 'Contents'
    (contents / 'MacOS').mkdir(parents=True)
    (contents / 'Frameworks').mkdir()
    shutil.copytree(ROOT / 'platforms/vendor/sparkle/Sparkle.framework', contents / 'Frameworks/Sparkle.framework', symlinks=True)
    identifier = 'com.clipboardnotes.feedcheck.' + uuid.uuid4().hex
    data = json.loads((ROOT / 'scripts/release/config.json').read_text())
    info = {'CFBundleIdentifier': identifier, 'CFBundleExecutable': 'FeedCheck', 'CFBundleName': 'FeedCheck',
            'CFBundlePackageType': 'APPL', 'CFBundleVersion': args.host_build or str(data['build']), 'CFBundleShortVersionString': data['version'],
            'SUFeedURL': data['feed_base_url'] + '/macos-arm64.xml', 'SUPublicEDKey': data['public_key'],
            'SUEnableAutomaticChecks': False, 'SUAutomaticallyUpdate': False, 'SUShowReleaseNotes': False}
    (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
    subprocess.run(['swiftc', '-parse-as-library', str(ROOT / 'tests/release/SparkleFeedCheck.swift'), '-F', str(ROOT / 'platforms/vendor/sparkle'),
                    '-framework', 'Sparkle', '-Xlinker', '-rpath', '-Xlinker', '@executable_path/../Frameworks',
                    '-o', str(contents / 'MacOS/FeedCheck')], check=True)
    subprocess.run(['codesign', '--force', '--deep', '--sign', '-', str(app)], check=True, capture_output=True)
    try:
        subprocess.run([str(contents / 'MacOS/FeedCheck'), args.expected_build], check=True, timeout=40)
    finally:
        subprocess.run(['defaults', 'delete', identifier], capture_output=True)
