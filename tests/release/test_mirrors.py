import base64
import hashlib
import json
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/release'))
from appcast import make_feed, validate_feed
from configure import artifact_url, config, settings, source_config
from mirrors import feed_for


class SourceTests(unittest.TestCase):
    def test_platform_metadata_has_one_version_and_default_feed(self):
        data = config()
        version = data['version']
        plist = plistlib.loads((ROOT / 'platforms/macos/ClipboardNotesApp/Resources/Info.plist').read_bytes())
        self.assertEqual(plist['CFBundleShortVersionString'], version)
        self.assertEqual(plist['SUFeedURL'], data['feed_base_url'] + '/macos-arm64.xml')
        header = (ROOT / 'platforms/windows/src/update_config.h').read_text(encoding='utf-8')
        self.assertIn('UpdateVersion = L"' + version + '"', header)
        self.assertIn(data['feed_base_url'] + '/windows.xml', header)
        self.assertEqual(json.loads((ROOT / 'browser-extension/manifest.json').read_bytes())['version'], version)
        self.assertIn('assemblyIdentity version="' + version + '.0"', (ROOT / 'platforms/windows/app.manifest').read_text())
        for f in ('core/Cargo.toml', 'core/Cargo.lock'):
            self.assertIn('name = "clipboard-notes-core"\nversion = "' + version + '"',
                          (ROOT / f).read_text(encoding='utf-8'))

    def test_default_and_named_sources(self):
        raw = settings()
        for name in ('github', 'gitee'):
            data = config(name)
            self.assertEqual(data, source_config(raw, name))
            self.assertEqual(data['download_base_url'], data['repository_url'] + '/releases/download')
            self.assertTrue(data['feed_base_url'].endswith('/' + raw['sources'][name]['directory']))
        self.assertEqual(config(), config(raw['default_source']))

    def test_unknown_source_unsafe_origin_and_feed_collision_rejected(self):
        with self.assertRaises(ValueError):
            config('unknown')
        for key, bad in [('raw_root', 'http://example.org'), ('repository_url', 'https://secret@example.org'),
                         ('raw_root', 'https://example.org?key=1'), ('directory', '../public'),
                         ('directory', settings()['sources']['gitee']['directory'])]:
            data = settings()
            data['sources']['github'][key] = bad
            with self.subTest(key=key), self.assertRaises(ValueError):
                source_config(data, 'gitee')

    @patch('mirrors.verify_download')
    def test_mirrored_installers_keep_signature_and_verify_each_download(self, download):
        with tempfile.TemporaryDirectory() as td:
            file = Path(td) / 'example-setup.exe'
            file.write_bytes(b'signed installer')
            key = Ed25519PrivateKey.generate()
            public = base64.b64encode(key.public_key().public_bytes_raw()).decode()
            origin = dict(config('github'), public_key=public)
            raw = make_feed(origin, 'windows', file, artifact_url(origin, file.name), key)
            sha = hashlib.sha256(file.read_bytes()).hexdigest()
            meta = dict(filename=file.name, platform='windows', purpose='update', sha256=sha, version=origin['version'])
            for name in ('gitee', 'github'):
                source = dict(config(name), public_key=public)
                xml = feed_for(source, (meta, file, raw))
                download.assert_called_with(artifact_url(source, file.name), sha)
                self.assertEqual(validate_feed(xml, file, public).get('url'), artifact_url(source, file.name))
                self.assertEqual(ET.fromstring(xml).findtext('channel/item/link'),
                                 source['releases_url'] + '/tag/v' + source['version'])
            self.assertEqual(download.call_count, 2)
            download.side_effect = ValueError('download mismatch')
            with self.assertRaisesRegex(ValueError, 'download mismatch'):
                feed_for(origin, (meta, file, raw))
            with self.assertRaisesRegex(ValueError, 'Manual downloads'):
                feed_for(origin, (dict(meta, purpose='download'), file, raw))
