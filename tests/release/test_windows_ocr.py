"""The offline OCR builder must reject damaged sources before extraction."""
import hashlib
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts/release'))
import windows_ocr as ocr


class OCRDependencyTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.cache = Path(temp.name)
        patch = mock.patch.object(ocr, 'CACHE', self.cache)
        patch.start()
        self.addCleanup(patch.stop)
        self.name = 'sample.7z'
        digest = hashlib.sha256(b'verified source').hexdigest()
        patch = mock.patch.dict(ocr.DOWNLOADS, {self.name: ('https://example.invalid/ocr', digest)})
        patch.start()
        self.addCleanup(patch.stop)

    @mock.patch('windows_ocr.urllib.request.urlopen')
    @mock.patch('windows_ocr.time.sleep')
    def test_only_a_verified_retry_can_populate_the_cache(self, sleep, download):
        download.side_effect = [TimeoutError(), io.BytesIO(b'truncated'), io.BytesIO(b'verified source')]
        path = ocr.fetch(self.name)
        self.assertEqual(path.read_bytes(), b'verified source')
        self.assertEqual(ocr.fetch(self.name), path)
        self.assertEqual(download.call_count, 3)
        self.assertEqual(sleep.call_count, 2)
        self.assertEqual(list(self.cache.iterdir()), [path])

    @mock.patch('windows_ocr.urllib.request.urlopen')
    @mock.patch('windows_ocr.time.sleep')
    def test_failed_download_is_never_cached(self, _sleep, download):
        download.side_effect = [io.BytesIO(b'wrong') for _ in range(3)]
        with self.assertRaisesRegex(ValueError, 'SHA-256'):
            ocr.fetch(self.name)
        self.assertFalse(list(self.cache.iterdir()))

    def test_modified_cached_runtime_rejected_before_unpack(self):
        (self.cache / 'windows-clib.7z').write_bytes(b'corrupt')
        with mock.patch.object(ocr, 'extract_dll') as extract:
            with self.assertRaisesRegex(ValueError, 'SHA-256'):
                ocr.stage(self.cache / 'out')
            extract.assert_not_called()

    def test_installer_whitelist_matches_portable_payload(self):
        source = Path(__file__).resolve().parents[2] / 'platforms/windows/installer.nsi'
        macro = source.read_text().split('!macro OCRFiles Action')[1].split('!macroend')[0]
        files = {line.split('"')[1] for line in macro.splitlines() if '!insertmacro' in line}
        self.assertEqual(files, set(ocr.FILES))


if __name__ == '__main__':
    unittest.main()
