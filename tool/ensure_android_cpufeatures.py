#!/usr/bin/env python3
"""Ensure pinned AOSP cpu-features compatibility sources exist for Android libvpx."""
import base64
import hashlib
import os
from pathlib import Path
import shutil
import sys
import tempfile
import urllib.request

CPU_FEATURES_REVISION = 'c4bdd155116a9b42767534b35e93f83a91e4a06f'
CPU_FEATURES_SHA256 = {
    'cpu-features.c': '1b8a88eb7d3a5437d17e12475539398d3e1c5eef13d85941679841254af0a8f5',
    'cpu-features.h': 'f4989fabece7ea538e3c1272dca47f8a9a4423a87c79a1344a2611e884cb7319',
}


def ensure_cpu_features(directory: Path, opener=None):
    opener = opener or urllib.request.urlopen
    mirror = os.environ.get('OPX_SOURCE_MIRROR', '').rstrip('/')
    mirror_only = os.environ.get('OPX_SOURCE_MIRROR_ONLY') == '1'
    directory.mkdir(parents=True, exist_ok=True)
    for name, expected in CPU_FEATURES_SHA256.items():
        dest = directory / name
        if dest.is_file() and hashlib.sha256(dest.read_bytes()).hexdigest() == expected:
            continue
        data = None
        if mirror:
            mirror_url = f'{mirror}/sha256/{expected}/{name}'
            try:
                with opener(mirror_url, timeout=30) as response:
                    data = response.read()
            except Exception:
                if mirror_only:
                    raise RuntimeError(f'Source mirror miss (OPX_SOURCE_MIRROR_ONLY=1): {mirror_url}')
        if data is None:
            if mirror_only:
                raise RuntimeError('OPX_SOURCE_MIRROR is required when OPX_SOURCE_MIRROR_ONLY=1')
            url = (f'https://android.googlesource.com/platform/ndk/+/{CPU_FEATURES_REVISION}/'
                   f'sources/android/cpufeatures/{name}?format=TEXT')
            with opener(url, timeout=30) as response:
                data = base64.b64decode(b''.join(response.read().split()), validate=True)
        if hashlib.sha256(data).hexdigest() != expected:
            raise RuntimeError(f'AOSP cpu-features checksum mismatch: {name}')
        with tempfile.NamedTemporaryFile(dir=directory, delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(data)
        os.replace(temporary, dest)
    header = (directory / 'cpu-features.h').read_text()
    notice = header[:header.index('*/') + 2] + '\n'
    (directory / 'NOTICE').write_text(notice)


def main():
    jni_root = Path(sys.argv[1]).resolve()
    features = jni_root.parent / 'android-cpufeatures'
    ensure_cpu_features(features)
    notices = jni_root / 'libvlc/assets/licenses'
    notices.mkdir(parents=True, exist_ok=True)
    shutil.copy2(features / 'NOTICE', notices / 'android-cpufeatures.txt')


if __name__ == '__main__':
    main()
