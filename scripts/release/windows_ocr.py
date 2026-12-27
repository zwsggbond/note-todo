#!/usr/bin/env python3
"""Stage the pinned CPU-only x64 runtime and PP-OCRv3 Chinese/English models."""
import argparse
import hashlib
from http.client import HTTPException
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import urllib.request
import zipfile

CACHE = Path(__file__).resolve().parents[2] / 'platforms/vendor/ocr-downloads'
RAPID = 'https://raw.githubusercontent.com/RapidAI/RapidOcrOnnx/1.2.2/'
ORT = 'https://raw.githubusercontent.com/microsoft/onnxruntime/v1.14.0/'
DOWNLOADS = {
    'windows-clib.7z': (
        'https://github.com/RapidAI/RapidOcrOnnx/releases/download/1.2.2/windows-clib.7z',
        'aaa698d93c7ca1350cb1fa2261b5b6f373d8d2e309b6024e116da2ae966300df'),
    'rapidocr_onnxruntime-1.2.13.whl': (
        'https://files.pythonhosted.org/packages/96/68/6159e6304675ccc788e10b2bca276e8262a8be639f03ecf34d1f9cb2c86f/'
        'rapidocr_onnxruntime-1.2.13-py3-none-any.whl',
        '5a88f030a768072f43ceb63992ca683c6d63a39cf7d19987ea261b9d5ba941f2'),
    'RapidOcrOnnx-LICENSE': (RAPID + 'LICENSE', 'c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4'),
    'ORT-LICENSE': (ORT + 'LICENSE', '2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c'),
    'ORT-NOTICES': (ORT + 'ThirdPartyNotices.txt', 'cc63920441c5681cfb1663caf1de1858349b517fc1bed9ca669a85bc526cd13e'),
}
DLL = 'RapidOcrOnnx.dll'
MODELS = ('ch_PP-OCRv3_det_infer.onnx', 'ch_ppocr_mobile_v2.0_cls_infer.onnx', 'ch_PP-OCRv3_rec_infer.onnx')
KEYS = 'ppocr_keys_v1.txt'
NOTICES = 'LICENSES.txt'
FILES = (DLL, *MODELS, KEYS, NOTICES)


def verify(path, digest):
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise ValueError('OCR SHA-256 mismatch: ' + str(path))


def fetch(name):
    url, digest = DOWNLOADS[name]
    archive = CACHE / name
    CACHE.mkdir(parents=True, exist_ok=True)
    if archive.exists():
        verify(archive, digest)
        return archive
    with tempfile.TemporaryDirectory(dir=CACHE) as temp:
        part = Path(temp) / name
        for attempt in range(3):
            try:
                with urllib.request.urlopen(url, timeout=90) as response, part.open('wb') as output:
                    shutil.copyfileobj(response, output)
                verify(part, digest)
                part.replace(archive)
                return archive
            except (OSError, HTTPException, ValueError):
                if attempt == 2:
                    raise
                time.sleep(2 ** attempt)


def extract_dll(archive, target):
    # Windows and macOS ship libarchive tar. Linux GNU tar needs 7z or bsdtar.
    member = 'windows-clib/win-CLIB-CPU-x64/bin/' + DLL
    for tool in ('bsdtar', '7zz', '7z', 'tar'):
        exe = shutil.which(tool)
        if exe:
            cmd = [exe, 'e', '-so', str(archive), member] if tool.startswith('7') else [
                exe, '-xOf', str(archive), member]
            with target.open('wb') as output:
                if subprocess.run(cmd, stdout=output, stderr=subprocess.PIPE).returncode == 0:
                    verify(target, '4a6410864e77b6b093d5912b7de07f026fc8021ac8bf083c49c657a9b1d20733')
                    return
    raise RuntimeError('Install bsdtar or 7-Zip to extract the Windows OCR runtime')


def stage(target):
    archives = {name: fetch(name) for name in DOWNLOADS}
    target.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as temp:
        payload = Path(temp)
        extract_dll(archives['windows-clib.7z'], payload / DLL)
        # Treat the pinned wheel as a ZIP data archive. No Python code is installed or run.
        with zipfile.ZipFile(archives['rapidocr_onnxruntime-1.2.13.whl']) as models:
            for name in MODELS:
                (payload / name).write_bytes(models.read('rapidocr_onnxruntime/models/' + name))
        # The recognition model ends with the exact 6,623-entry UTF-8 dictionary
        # from RapidOcrOnnx 1.2.2 models/ppocr_keys_v1.txt. Verify it independently.
        with (payload / MODELS[-1]).open('rb') as model:
            model.seek(-26249, 2)
            (payload / KEYS).write_bytes(model.read())
        verify(payload / KEYS, '28b2362ad4ab2dc38769aa72feb535e3a9ddb3fd2a7585a05920e6393b1dc7f7')
        (payload / NOTICES).write_bytes(b'\n\n'.join((
            b'RapidAI/RapidOcrOnnx 1.2.2, RapidOCR 1.2.13, PaddleOCR PP-OCRv3, OpenCV 4.6.0',
            archives['RapidOcrOnnx-LICENSE'].read_bytes(),
            b'ONNX Runtime 1.14.0',
            archives['ORT-LICENSE'].read_bytes(),
            b'Clipper 6.4.2, Copyright Angus Johnson 2010-2017, Boost Software License 1.0 (included below)',
            archives['ORT-NOTICES'].read_bytes())))
        for name in FILES:
            (payload / name).replace(target / name)
    print('Verified Windows offline OCR:', target)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('target', type=Path)
    stage(parser.parse_args().target)
