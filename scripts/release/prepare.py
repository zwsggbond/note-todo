#!/usr/bin/env python3
"""Prepare a signed release bundle after the platform packaging checks."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
from appcast import PLATFORMS, load_key, make_feed, validate_feed
from configure import ROOT, config, artifact_url

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', choices=PLATFORMS, required=True)
    parser.add_argument('--artifact', type=Path, required=True)
    parser.add_argument('--download-only', action='store_true', help='Manual download, never used as an update enclosure')
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--platform-signed', action='store_true')
    mode.add_argument('--community', action='store_true', help='Community build without trusted OS signing')
    args = parser.parse_args()
    data = config()
    if subprocess.check_output(['git', 'status', '--porcelain'], cwd=ROOT, text=True).strip():
        parser.error('Commit all source changes before preparing release metadata')
    path = args.artifact.resolve()
    key_path = os.environ.get('UPDATE_SIGNING_KEY_FILE')
    if not key_path:
        parser.error('Set UPDATE_SIGNING_KEY_FILE')
    url = artifact_url(data, path.name, 'download' if args.download_only else 'update')
    xml = make_feed(data, args.platform, path, url, load_key(key_path, data['public_key']))
    validate_feed(xml, path, data['public_key'])
    path.with_suffix(path.suffix + '.xml').write_bytes(xml)
    metadata = {
        'platform': args.platform, 'version': data['version'], 'build': data['build'],
        'commit': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
        'filename': path.name, 'sha256': hashlib.sha256(path.read_bytes()).hexdigest(),
        'url': url, 'platform_signed': args.platform_signed,
        'distribution': 'community' if args.community else 'trusted',
        'purpose': 'download' if args.download_only else 'update',
    }
    path.with_suffix(path.suffix + '.json').write_text(json.dumps(metadata, indent=2) + '\n')
    print('Prepared:', path.name)

if __name__ == '__main__':
    main()
