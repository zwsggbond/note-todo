#!/usr/bin/env python3
"""Build signed appcasts. The private seed is read only from an external file."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import xml.etree.ElementTree as ET
from urllib.parse import urlparse
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey
from cryptography.hazmat.primitives import serialization
from configure import ROOT, config, release_url

NS = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
ET.register_namespace('sparkle', NS)
PLATFORMS = ('macos-arm64', 'macos-x86_64', 'windows')

def load_key(path, public_key):
    key = Ed25519PrivateKey.from_private_bytes(base64.b64decode(Path(path).read_bytes().strip(), validate=True))
    public = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    if base64.b64encode(public).decode() != public_key:
        raise ValueError('Signing key does not match the public key embedded in the application')
    return key

def make_feed(data, platform, artifact=None, url=None, key=None, notes=''):
    if platform not in PLATFORMS:
        raise ValueError('Unsupported platform')
    rss = ET.Element('rss', {'version': '2.0'})
    channel = ET.SubElement(rss, 'channel')
    ET.SubElement(channel, 'title').text = 'note-todo — ' + platform
    ET.SubElement(channel, 'link').text = data['releases_url']
    ET.SubElement(channel, 'description').text = 'note-todo stable updates'
    if artifact is not None:
        if not url or urlparse(url).scheme != 'https' or not urlparse(url).hostname or urlparse(url).username:
            raise ValueError('An unauthenticated HTTPS download URL is required')
        raw = Path(artifact).read_bytes()
        if not raw:
            raise ValueError('Empty update artifact')
        signature = key.sign(raw)
        Ed25519PublicKey.from_public_bytes(base64.b64decode(data['public_key'])).verify(signature, raw)
        item = ET.SubElement(channel, 'item')
        ET.SubElement(item, 'title').text = 'note-todo ' + data['version']
        # Keep release notes in the system browser; no embedded browser engine.
        ET.SubElement(item, 'link').text = (
            data['repository_url'] + '/releases/tag/v' + data['version']
            if 'sources' in data or data.get('release_backend') == 'github' else release_url(data) + '/index.html'
        )
        ET.SubElement(item, '{' + NS + '}version').text = str(data['build'])
        ET.SubElement(item, '{' + NS + '}shortVersionString').text = data['version']
        if platform.startswith('macos'):
            ET.SubElement(item, '{' + NS + '}minimumSystemVersion').text = '13.0'
        ET.SubElement(item, 'enclosure', {
            'url': url, 'length': str(len(raw)), 'type': 'application/octet-stream',
            '{' + NS + '}version': str(data['build']),
            '{' + NS + '}shortVersionString': data['version'],
            '{' + NS + '}edSignature': base64.b64encode(signature).decode(),
            '{' + NS + '}os': 'windows' if platform == 'windows' else 'macos',
        })
    return ET.tostring(rss, encoding='utf-8', xml_declaration=True) + b'\n'

def validate_feed(xml, artifact, public_key):
    root = ET.fromstring(xml)
    enclosure = root.find('./channel/item/enclosure')
    if enclosure is None:
        raise ValueError('Missing update enclosure')
    raw = Path(artifact).read_bytes()
    if int(enclosure.attrib['length']) != len(raw):
        raise ValueError('Artifact length mismatch')
    Ed25519PublicKey.from_public_bytes(base64.b64decode(public_key)).verify(
        base64.b64decode(enclosure.attrib['{' + NS + '}edSignature']), raw)
    return enclosure

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', choices=PLATFORMS, required=True)
    parser.add_argument('--artifact', type=Path, required=True)
    parser.add_argument('--url', required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--key-file', default=os.environ.get('UPDATE_SIGNING_KEY_FILE'))
    args = parser.parse_args()
    if not args.key_file:
        parser.error('Set UPDATE_SIGNING_KEY_FILE to the external Ed25519 seed file')
    data = config()
    xml = make_feed(data, args.platform, args.artifact, args.url, load_key(args.key_file, data['public_key']))
    validate_feed(xml, args.artifact, data['public_key'])
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(xml)
    print('Signed feed:', args.output)

if __name__ == '__main__':
    main()
