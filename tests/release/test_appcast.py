import base64
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from unittest.mock import patch
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/release'))
from appcast import make_feed, validate_feed, load_key, NS, PLATFORMS
from bundle import validate_bundle

class AppcastTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name)
        self.artifact = self.path / 'ClipboardNotes.zip'
        self.artifact.write_bytes(b'PK\x03\x04signed artifact bytes')
        self.key = Ed25519PrivateKey.generate()
        self.public = base64.b64encode(self.key.public_key().public_bytes(
            serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
        self.data = {'version': '2.0.0', 'build': 20000, 'public_key': self.public,
                     'releases_url': 'https://updates.example.com/channels/stable/index.html',
                     'download_base_url': 'https://updates.example.com/releases'}
        self.url = 'https://updates.example.com/releases/v2.0.0/ClipboardNotes.zip'

    def feed(self, platform='macos-arm64'):
        return make_feed(self.data, platform, self.artifact, self.url, self.key)

    def test_both_platforms_and_empty_bootstrap(self):
        for platform in PLATFORMS:
            with self.subTest(platform=platform):
                enclosure = validate_feed(self.feed(platform), self.artifact, self.public)
                self.assertEqual(enclosure.attrib['{' + NS + '}version'], '20000')
                self.assertEqual(enclosure.attrib['url'], self.url)
                self.assertIsNone(ET.fromstring(make_feed(self.data, platform)).find('./channel/item'))

    def test_github_release_page_and_download_have_distinct_urls(self):
        repo = 'https://github.com/example/note-todo'
        self.data.update(repository_url=repo, release_backend='github',
                         download_base_url=repo + '/releases/download')
        self.url = repo + '/releases/download/v2.0.0/ClipboardNotes.zip'
        item = ET.fromstring(self.feed()).find('./channel/item')
        self.assertEqual(item.findtext('link'), repo + '/releases/tag/v2.0.0')
        self.assertEqual(item.find('enclosure').get('url'), self.url)

    def test_tampered_same_length_archive_rejected(self):
        xml = self.feed()
        self.artifact.write_bytes(b'X' * len(self.artifact.read_bytes()))
        with self.assertRaises(InvalidSignature): validate_feed(xml, self.artifact, self.public)

    def test_truncated_archive_rejected(self):
        xml = self.feed()
        self.artifact.write_bytes(b'PK')
        with self.assertRaises(ValueError): validate_feed(xml, self.artifact, self.public)

    def test_wrong_public_key_rejected(self):
        public = Ed25519PrivateKey.generate().public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        with self.assertRaises(InvalidSignature): validate_feed(self.feed(), self.artifact, base64.b64encode(public))

    def test_insecure_or_credentialed_urls_rejected(self):
        for url in ['http://gitee.com/a.zip', 'file:///a.zip', 'https://token@gitee.com/a.zip']:
            with self.subTest(url=url), self.assertRaises(ValueError):
                make_feed(self.data, 'windows', self.artifact, url, self.key)

    def test_signing_key_must_match_embedded_key(self):
        seed = Ed25519PrivateKey.generate().private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption())
        key_file = self.path / 'key'
        key_file.write_bytes(base64.b64encode(seed))
        with self.assertRaises(ValueError): load_key(key_file, self.public)

    def test_feed_xml_escapes_urls(self):
        url = self.url + '?a=1&b=2'
        xml = make_feed(self.data, 'windows', self.artifact, url, self.key)
        self.assertEqual(validate_feed(xml, self.artifact, self.public).attrib['url'], url)

    def test_publish_rejects_wrong_commit_and_republished_build(self):
        import hashlib
        metadata = {'version': '2.0.0', 'build': 20000, 'commit': 'abc', 'filename': self.artifact.name,
                    'sha256': hashlib.sha256(self.artifact.read_bytes()).hexdigest(), 'url': self.url,
                    'platform': 'macos-arm64', 'platform_signed': True}
        m = self.path / 'bundle.json'
        m.write_text(json.dumps(metadata))
        self.artifact.with_suffix('.zip.xml').write_bytes(self.feed())
        with self.assertRaises(ValueError): validate_bundle(m, self.data, 'wrong')
        (self.path / 'updates').mkdir()
        (self.path / 'updates/macos-arm64.xml').write_bytes(make_feed(self.data, 'macos-arm64'))
        metadata.update(platform_signed=False, distribution='community')
        m.write_text(json.dumps(metadata))
        with patch('bundle.ROOT', self.path):
            self.assertEqual(validate_bundle(m, self.data, 'abc')[0]['distribution'], 'community')
            metadata['distribution'] = 'trusted'
            m.write_text(json.dumps(metadata))
            with self.assertRaises(ValueError): validate_bundle(m, self.data, 'abc')
            metadata['distribution'] = 'community'
            m.write_text(json.dumps(metadata))
            original = self.artifact.read_bytes()
            self.artifact.write_bytes(b'X' + original[1:])
            with self.assertRaises(ValueError): validate_bundle(m, self.data, 'abc')
            self.artifact.write_bytes(original)
        (self.path / 'updates/macos-arm64.xml').write_bytes(self.feed())
        with patch('bundle.ROOT', self.path), self.assertRaises(ValueError): validate_bundle(m, self.data, 'abc')

if __name__ == '__main__': unittest.main()
