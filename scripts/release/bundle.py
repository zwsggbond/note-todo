"""Verify signed release artifacts independently of the hosting provider."""
import hashlib
import json
from pathlib import Path
import urllib.request
import xml.etree.ElementTree as ET
from appcast import NS, validate_feed
from configure import ROOT, artifact_url

def validate_bundle(metadata_path, data, commit, published=False):
    metadata = json.loads(metadata_path.read_text())
    filename = metadata['filename']
    if not filename or Path(filename).name != filename or '\\' in filename:
        raise ValueError('Artifact filename must not contain a directory')
    artifact = metadata_path.parent / filename
    if metadata['version'] != data['version'] or metadata['build'] != data['build'] or metadata['commit'] != commit:
        raise ValueError('Package must match the current version, build and source commit')
    if metadata.get('distribution') != 'community' and not metadata.get('platform_signed'):
        raise ValueError('Platform signing checks were not completed')
    if hashlib.sha256(artifact.read_bytes()).hexdigest() != metadata['sha256']:
        raise ValueError('Package checksum mismatch')
    xml = artifact.with_suffix(artifact.suffix + '.xml').read_bytes()
    enclosure = validate_feed(xml, artifact, data['public_key'])
    expected = artifact_url(data, filename, metadata.get('purpose', 'update'))
    if enclosure.attrib['url'] != expected or metadata['url'] != expected:
        raise ValueError('Download URL does not match this release')
    if enclosure.attrib['{' + NS + '}version'] != str(data['build']):
        raise ValueError('Feed build does not match release')
    platform = metadata['platform']
    if platform not in ('macos-arm64', 'macos-x86_64', 'windows'):
        raise ValueError('Unsupported platform')
    item = ET.fromstring(xml).find('./channel/item')
    if (item.findtext('{' + NS + '}version') != str(data['build'])
            or item.findtext('{' + NS + '}shortVersionString') != data['version']
            or enclosure.attrib.get('{' + NS + '}shortVersionString') != data['version']
            or enclosure.attrib.get('{' + NS + '}os') != ('windows' if platform == 'windows' else 'macos')):
        raise ValueError('Feed version/platform does not match the package')
    old_feed = ROOT / 'updates' / (platform + '.xml')
    versions = ET.fromstring(old_feed.read_bytes()).findall('./channel/item/{' + NS + '}version')
    if not published and any(int(item.text) >= data['build'] for item in versions):
        raise ValueError('Build must increase; this feed has already published this or a newer build')
    return metadata, artifact, xml

def validate_purposes(bundles, downloads):
    if any(m.get('purpose', 'update') != 'update' for m, _, _ in bundles):
        raise ValueError('Manual downloads cannot be used as client update bundles')
    if any(m.get('purpose') != 'download' for m, _, _ in downloads):
        raise ValueError('Extra downloads must be prepared with --download-only')
    names = [m['filename'] for m, _, _ in bundles + downloads]
    if len(names) != len(set(names)):
        raise ValueError('Duplicate release filenames')


def verify_download(url, sha256):
    # No token/cookies: these are the exact bytes an installed client will receive.
    with urllib.request.urlopen(url, timeout=120) as response:
        digest = hashlib.sha256()
        while True:
            block = response.read(1024 * 1024)
            if not block:
                break
            digest.update(block)
    if digest.hexdigest() != sha256:
        raise ValueError('Anonymous download is inaccessible or differs from signed package')

