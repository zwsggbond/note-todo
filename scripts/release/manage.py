#!/usr/bin/env python3
"""Inspect release readiness or prepare a new version; never publishes implicitly."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import urllib.request
import xml.etree.ElementTree as ET
from configure import ROOT, VERSION_FILES, config, settings, main as configure


def version_tuple(value):
    if not re.fullmatch(r'(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)', value):
        raise ValueError('Use major.minor.patch without leading zeros')
    return tuple(map(int, value.split('.')))


def next_config(data, version, build=None):
    if version_tuple(version) <= version_tuple(data['version']):
        raise ValueError('New version must be greater than the current version')
    build = data['build'] + 1 if build is None else build
    if isinstance(build, bool) or not isinstance(build, int) or build <= data['build']:
        raise ValueError('Build must increase')
    return dict(data, version=version, build=build)


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT, text=True).strip()


def status(online=False):
    data = config()
    report = {'version': data['version'], 'build': data['build'], 'distribution': 'community',
              'repository': data['repository_url'],
              'branch': git('branch', '--show-current'), 'commit': git('rev-parse', 'HEAD'),
              'working_tree_clean': not bool(git('status', '--porcelain')),
              'release_notes_exist': (ROOT / 'docs/release-notes' / (data['version'] + '.md')).is_file(),
              'bundles': [], 'missing_platforms': []}
    from mirrors import checked_bundle
    report['default_source'] = data['default_source']
    report['sources'] = {k: config(k)['feed_base_url'] for k in data['sources']}
    platforms = set()
    for path in sorted((ROOT / 'dist').glob('*.json')):
        try:
            metadata, _, _ = checked_bundle(path, data)
            if metadata.get('purpose', 'update') == 'update':
                platforms.add(metadata['platform'])
            report['bundles'].append({'file': path.name, 'valid': True, 'platform': metadata['platform'],
                                      'source_commit': metadata['commit']})
        except Exception as error:
            report['bundles'].append({'file': path.name, 'valid': False, 'reason': str(error)})
    if 'windows' not in platforms:
        report['missing_platforms'].append('windows')
    if not platforms.intersection({'macos-arm64', 'macos-x86_64'}):
        report['missing_platforms'].append('macos (at least one architecture)')
    report['note'] = 'Package validity does not prove installation/upgrade runtime acceptance.'
    if online:
        report['online_feeds'] = {}
        for name, base in report['sources'].items():
            results = report['online_feeds'][name] = {}
            for platform in ('macos-arm64', 'macos-x86_64', 'windows'):
                try:
                    with urllib.request.urlopen(base + '/' + platform + '.xml', timeout=20) as response:
                        raw = response.read()
                    if raw != (ROOT / data['sources'][name]['directory'] / (platform + '.xml')).read_bytes():
                        raise ValueError('Remote feed differs from repository')
                    root = ET.fromstring(raw)
                    results[platform] = [v.text for v in root.findall(
                        './channel/item/{http://www.andymatuschak.org/xml-namespaces/sparkle}version')]
                except Exception as error:
                    results[platform] = {'error': str(error)}
    print(json.dumps(report, indent=2, ensure_ascii=False))


def prepare_version(version, build=None):
    data = next_config(settings(), version, build)
    notes = ROOT / 'docs/release-notes' / (version + '.md')
    if notes.exists() or git('tag', '--list', 'v' + version):
        raise ValueError('Version notes or local tag already exist; inspect before reusing')
    paths = [ROOT / 'scripts/release/config.json',
             ROOT / 'platforms/macos/ClipboardNotesApp/Resources/Info.plist',
             ROOT / 'platforms/windows/src/update_config.h']
    paths.extend(ROOT / name for name in VERSION_FILES)
    originals = {p: p.read_bytes() for p in paths}
    template = (ROOT / 'docs/release-notes/TEMPLATE.md').read_text(encoding='utf-8')
    try:
        paths[0].write_text(json.dumps(data, indent=2) + '\n')
        configure()
        notes.write_text(template.replace('<version>', version), encoding='utf-8')
    except Exception:
        for path, contents in originals.items():
            path.write_bytes(contents)
        notes.unlink(missing_ok=True)
        raise
    print('Prepared', version, 'build', data['build'], '; edit release notes, review and commit before packaging.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    check = commands.add_parser('status')
    check.add_argument('--online', action='store_true')
    bump = commands.add_parser('next')
    bump.add_argument('version')
    bump.add_argument('--build', type=int)
    args = parser.parse_args()
    try:
        if args.command == 'status': status(args.online)
        else: prepare_version(args.version, args.build)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, str(error) + '\n')
