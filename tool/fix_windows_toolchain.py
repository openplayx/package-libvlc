#!/usr/bin/env python3
"""Make generated MSYS2/Windows CMake toolchain.cmake prefer VLC's contrib prefix."""
import os
from pathlib import Path
import re
import sys

TOOLCHAIN_MARKER = '# OpenPlayX: contrib prefix first on native MSYS2 builds.'
TOOLCHAIN_BLOCK = (
    'list(PREPEND CMAKE_PREFIX_PATH "{prefix}")\n'
    'set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)\n'
)
FIND_ROOT = re.compile(r'^set\(CMAKE_FIND_ROOT_PATH (.+)\)$', re.M)


def windows_path(path: str) -> str:
    drive = re.match(r'^/([A-Za-z])(/.*)?$', path)
    return f'{drive.group(1).upper()}:{drive.group(2) or "/"}' if drive else path


def prefer_contrib_prefix(source: Path):
    for toolchain in source.glob('contrib/opx-windows-*/toolchain.cmake'):
        text = toolchain.read_text()
        base = text.split(TOOLCHAIN_MARKER)[0].rstrip('\n')
        root = FIND_ROOT.search(base)
        if not root:
            raise ValueError(f'{toolchain}: no CMAKE_FIND_ROOT_PATH to prefer')
        prefix = windows_path(root.group(1))
        base = FIND_ROOT.sub(lambda _: f'set(CMAKE_FIND_ROOT_PATH {prefix})', base)
        fixed = base + '\n' + TOOLCHAIN_MARKER + '\n' + TOOLCHAIN_BLOCK.format(prefix=prefix)
        if fixed == text:
            continue
        stat = toolchain.stat()
        toolchain.write_text(fixed)
        os.utime(toolchain, ns=(stat.st_atime_ns, stat.st_mtime_ns))


if __name__ == '__main__':
    prefer_contrib_prefix(Path(sys.argv[1]))
