#!/usr/bin/env python3
"""Negotiate visible video dimensions with desktop libVLC memory callbacks."""
from pathlib import Path
import sys


def patch(source: Path):
    path = source / 'modules/video_output/vmem.c'
    text = path.read_text()
    marker = '/* OpenPlayX: callbacks consume visible pixels, not decoder padding. */'
    if marker in text:
        return
    old = '    if (setup != NULL) {\n        char chroma[5];'
    new = ('    if (setup != NULL) {\n'
           f'        {marker}\n'
           '        fmt.i_width = fmt.i_visible_width;\n'
           '        fmt.i_height = fmt.i_visible_height;\n'
           '        char chroma[5];')
    if text.count(old) != 1:
        raise RuntimeError('Unrecognized VLC vmem format negotiation')
    path.write_text(text.replace(old, new))


if __name__ == '__main__':
    patch(Path(sys.argv[1]))
