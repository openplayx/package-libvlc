import os
import tempfile
import unittest
from pathlib import Path

import patch_vlc_contrib


class PreferContribPrefixTest(unittest.TestCase):
    def test_prepends_the_contrib_prefix_once_and_keeps_the_mtime(self):
        with tempfile.TemporaryDirectory() as root:
            toolchain = Path(root, 'contrib/opx-windows-x86_64/toolchain.cmake')
            toolchain.parent.mkdir(parents=True)
            toolchain.write_text('set(CMAKE_FIND_ROOT_PATH C:/vlc/contrib/x86_64-w64-mingw32)\n'
                                 'set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)\n')
            os.utime(toolchain, (1_700_000_000, 1_700_000_000))
            patch_vlc_contrib.prefer_contrib_prefix(Path(root))
            patch_vlc_contrib.prefer_contrib_prefix(Path(root))
            text = toolchain.read_text()
            self.assertEqual(text.count('list(PREPEND CMAKE_PREFIX_PATH '
                                        '"C:/vlc/contrib/x86_64-w64-mingw32")'), 1)
            self.assertEqual(toolchain.stat().st_mtime, 1_700_000_000)

    def test_msys_prefix_becomes_a_windows_path_and_old_blocks_are_replaced(self):
        with tempfile.TemporaryDirectory() as root:
            toolchain = Path(root, 'contrib/opx-windows-x86_64/toolchain.cmake')
            toolchain.parent.mkdir(parents=True)
            toolchain.write_text('set(CMAKE_FIND_ROOT_PATH /c/ci/vlc/contrib/x86_64-w64-mingw32)\n'
                                 + patch_vlc_contrib.TOOLCHAIN_MARKER
                                 + '\nlist(PREPEND CMAKE_PREFIX_PATH "/c/old")\n')
            patch_vlc_contrib.prefer_contrib_prefix(Path(root))
            text = toolchain.read_text()
            self.assertIn('set(CMAKE_FIND_ROOT_PATH C:/ci/vlc/contrib/x86_64-w64-mingw32)', text)
            self.assertIn('list(PREPEND CMAKE_PREFIX_PATH "C:/ci/vlc/contrib/x86_64-w64-mingw32")', text)
            self.assertIn('set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)', text)
            self.assertNotIn('/c/', text)
            self.assertEqual(text.count(patch_vlc_contrib.TOOLCHAIN_MARKER), 1)

    def test_other_targets_are_untouched(self):
        with tempfile.TemporaryDirectory() as root:
            toolchain = Path(root, 'contrib/opx-linux-arm64/toolchain.cmake')
            toolchain.parent.mkdir(parents=True)
            toolchain.write_text('set(CMAKE_FIND_ROOT_PATH /vlc/contrib)\n')
            patch_vlc_contrib.prefer_contrib_prefix(Path(root))
            self.assertNotIn('PREPEND', toolchain.read_text())


if __name__ == '__main__':
    unittest.main()
