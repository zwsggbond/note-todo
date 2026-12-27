#!/usr/bin/env python3
"""Create a manual-install PKG; Sparkle continues to use the app ZIP."""
import argparse
import plistlib
import subprocess
import tempfile
from pathlib import Path
from configure import ROOT, config
from sign_macos import verify_adhoc, verify_community


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--community', action='store_true')
    mode.add_argument('--adhoc', action='store_true')
    mode.add_argument('--trusted', action='store_true')
    args = parser.parse_args()
    data = config()
    folder = ROOT / 'platforms/macos'
    app = (folder / 'build/community' if args.adhoc else folder) / 'note-todo.app'
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    if info['CFBundleVersion'] != str(data['build']) or info['CFBundleShortVersionString'] != data['version']:
        raise ValueError('Build the current app before packaging')
    if args.trusted:
        subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
        subprocess.run(['spctl', '--assess', '--type', 'execute', str(app)], check=True)
    elif args.adhoc:
        verify_adhoc(app)
    else:
        verify_community(app)
    executable = app / 'Contents/MacOS' / info['CFBundleExecutable']
    arch = subprocess.check_output(['lipo', '-archs', str(executable)], text=True).strip()
    if arch not in ('arm64', 'x86_64'):
        raise ValueError('Expected a single supported macOS architecture')
    output = ROOT / 'dist' / ('note-todo-' + data['version'] + '-macos-' + arch + '.pkg')
    output.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='note-todo-pkg-') as temp:
        folder = Path(temp)
        payload = folder / 'root'
        target = payload / 'Applications/note-todo.app'
        target.parent.mkdir(parents=True)
        subprocess.run(['ditto', str(app), str(target)], check=True)
        components = folder / 'components.plist'
        subprocess.run(['pkgbuild', '--analyze', '--root', str(payload), str(components)], check=True)
        entries = plistlib.loads(components.read_bytes())
        for entry in entries:
            # Install at /Applications even if a development copy exists elsewhere.
            entry['BundleIsRelocatable'] = False
        components.write_bytes(plistlib.dumps(entries))
        subprocess.run(['pkgbuild', '--root', str(payload), '--component-plist', str(components),
                        '--identifier', 'com.clipboardnotes.installer', '--version', data['version'],
                        '--install-location', '/', str(output)], check=True)
    print('Manual installer:', output)

if __name__ == '__main__':
    main()
