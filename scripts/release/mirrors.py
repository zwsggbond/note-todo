#!/usr/bin/env python3
"""Prepare per-repository feeds only after the published update bytes match."""
import argparse
import json
from pathlib import Path
import subprocess
import xml.etree.ElementTree as ET

from appcast import NS, PLATFORMS, make_feed, validate_feed
from bundle import validate_bundle, validate_purposes, verify_download
from configure import ROOT, artifact_url, config, source_config


def checked_bundle(path, data, require_tag=False):
    """A released bundle belongs to its immutable tag, not a later documentation commit."""
    tag = 'v' + data['version']
    tagged = bool(subprocess.check_output(['git', 'tag', '--list', tag], cwd=ROOT).strip())
    if require_tag and not tagged:
        raise ValueError('Missing release tag ' + tag)
    ref = 'refs/tags/' + tag if tagged else 'HEAD'
    commit = subprocess.check_output(
        ['git', 'rev-parse', '--verify', ref + '^{commit}'], cwd=ROOT, text=True).strip()
    meta = json.loads(path.read_text(encoding='utf-8'))
    for name in data['sources']:
        source = source_config(data, name)
        if artifact_url(source, meta['filename']) == meta['url']:
            return validate_bundle(path, source, commit, published=tagged)
    raise ValueError('Package URL outside the configured release sources')


def feed_for(source, bundle):
    meta, artifact, xml = bundle
    validate_purposes([bundle], [])
    platform = meta['platform']
    if not ((platform == 'windows' and artifact.name.endswith('-setup.exe')) or
            (platform.startswith('macos-') and artifact.name.endswith('.zip'))):
        raise ValueError('Expected a Windows installer or a macOS update ZIP')
    target = artifact_url(source, artifact.name)
    verify_download(target, meta['sha256'])
    # Ed25519 covers the exact file bytes. Never re-sign a mirror or change its build.
    root = ET.fromstring(xml)
    if len(root.findall('./channel/item')) != 1:
        raise ValueError('Expect exactly one signed release')
    root.find('./channel/link').text = source['releases_url']
    root.find('./channel/item/link').text = source['releases_url'] + '/tag/v' + meta['version']
    root.find('./channel/item/enclosure').set('url', target)
    raw = ET.tostring(root, encoding='utf-8', xml_declaration=True) + b'\n'
    validate_feed(raw, artifact, source['public_key'])
    return raw


def generate(paths):
    data = config()
    bundles = [checked_bundle(path, data, require_tag=True) for path in paths]
    by_platform = {bundle[0]['platform']: bundle for bundle in bundles}
    if not bundles or len(by_platform) != len(bundles):
        raise ValueError('Supply one update bundle per released platform')
    pending = {}
    for name, entry in data['sources'].items():
        source = source_config(data, name)
        for platform in PLATFORMS:
            path = ROOT / entry['directory'] / (platform + '.xml')
            if platform not in by_platform:
                if not path.exists():
                    if ET.parse(ROOT / 'updates' / path.name).find('./channel/item') is not None:
                        raise ValueError('Supply the existing signed package for ' + platform)
                    pending[path] = make_feed(source, platform)
                continue
            raw = feed_for(source, by_platform[platform])
            if path.exists():
                for item in ET.parse(path).findall('./channel/item'):
                    old_build = int(item.findtext('{' + NS + '}version'))
                    old_sig = item.find('enclosure').get('{' + NS + '}edSignature')
                    new_sig = ET.fromstring(raw).find('./channel/item/enclosure').get('{' + NS + '}edSignature')
                    if old_build > data['build'] or (old_build == data['build'] and old_sig != new_sig):
                        raise ValueError('Refusing rollback or replacement for ' + platform)
            pending[path] = raw
    # No files are changed until all configured downloads and signatures pass.
    for path, raw in pending.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(raw)
        print(path.relative_to(ROOT))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundles', type=Path, nargs='+', help='Signed update .json files, never manual packages')
    generate(parser.parse_args().bundles)
