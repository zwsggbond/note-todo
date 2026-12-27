#!/usr/bin/env python3
"""Fetch pinned upstream binaries, verify SHA-256, then unpack outside Git."""
import argparse
import hashlib
from pathlib import Path
import shutil
import tarfile
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[2]
DEPENDENCIES = {
    'macos': ('sparkle', 'Sparkle-2.10.0.tar.xz',
              'https://github.com/sparkle-project/Sparkle/releases/download/2.10.0/',
              'c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c'),
    'windows': ('winsparkle', 'WinSparkle-0.9.4.zip',
                'https://github.com/vslavik/winsparkle/releases/download/v0.9.4/',
                '6037df37fc263bd1650a1c4949681a9d40ffe991d01f35892a406cb5d103c976'),
}

def fetch(platform):
    directory, name, base, digest = DEPENDENCIES[platform]
    cache = ROOT / 'platforms/vendor'
    cache.mkdir(parents=True, exist_ok=True)
    archive, target = cache / name, cache / directory
    if not archive.exists():
        with tempfile.NamedTemporaryFile(dir=cache, delete=False) as tmp:
            temporary = Path(tmp.name)
        try:
            with urllib.request.urlopen(base + name, timeout=60) as response, temporary.open('wb') as output:
                shutil.copyfileobj(response, output)
            if hashlib.sha256(temporary.read_bytes()).hexdigest() != digest:
                raise ValueError('Downloaded framework checksum mismatch')
            temporary.replace(archive)
        finally:
            temporary.unlink(missing_ok=True)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        raise ValueError('Cached framework checksum mismatch; remove ' + str(archive))
    # Always restore verified contents; a stale/modified extracted DLL is not trusted.
    if target.exists():
        shutil.rmtree(target)
    target.mkdir()
    if name.endswith('.zip'):
        with zipfile.ZipFile(archive) as source:
            source.extractall(target)
    else:
        with tarfile.open(archive) as source:
            source.extractall(target)  # SHA-pinned official archive with framework symlinks.
    print('Verified:', directory)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('platform', choices=DEPENDENCIES)
    fetch(parser.parse_args().platform)
