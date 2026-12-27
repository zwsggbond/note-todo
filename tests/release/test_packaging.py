import tempfile
from pathlib import Path
import sys
import unittest
import zipfile
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts/release'))
from package_windows_portable import package, FILES
from bundle import validate_purposes

class PackagingTests(unittest.TestCase):
    def test_portable_includes_runtime_but_not_user_data_or_installed_marker(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'ocr').mkdir()
            for name in FILES + ('notes.db', 'installed.flag', 'storage-location.sqlite', 'ocr/private.bmp'):
                (root / name).write_bytes(name.encode())
            archive = root / 'portable.zip'
            package(root, archive)
            with zipfile.ZipFile(archive) as result:
                self.assertEqual(set(result.namelist()), set(FILES) | {'使用说明.txt'})
                self.assertEqual(result.read('WinSparkle.dll'), b'WinSparkle.dll')
                self.assertEqual(result.read('ocr/RapidOcrOnnx.dll'), b'ocr/RapidOcrOnnx.dll')
                self.assertEqual(len([p for p in result.namelist() if p.endswith('.onnx')]), 3)
            model = root / 'ocr/ch_PP-OCRv3_rec_infer.onnx'
            model.unlink()
            with self.assertRaises(ValueError): package(root, archive)
            model.write_bytes(b'model')
            (root / 'WinSparkle.dll').unlink()
            with self.assertRaises(ValueError): package(root, archive)

    def test_manual_downloads_cannot_be_advertised_as_auto_updates(self):
        update = ({'filename': 'update.zip'}, None, None)
        download = ({'filename': 'manual.pkg', 'purpose': 'download'}, None, None)
        validate_purposes([update], [download])
        with self.assertRaises(ValueError): validate_purposes([download], [])
        with self.assertRaises(ValueError): validate_purposes([update], [update])
        with self.assertRaises(ValueError): validate_purposes([update, update], [])

if __name__ == '__main__': unittest.main()
