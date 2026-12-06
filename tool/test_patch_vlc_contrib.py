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



class TigerTest(unittest.TestCase):
    def test_tiger_is_not_selected_on_windows(self):
        with tempfile.TemporaryDirectory() as root:
            rules = Path(root, 'contrib/src/tiger/rules.mak')
            rules.parent.mkdir(parents=True)
            rules.write_text('ifeq ($(call need_pkg,"pangocairo >= 0.16"),)\n'
                             '# only available if the system has pangocairo\n'
                             'PKGS += tiger\nendif\n')
            for _ in range(2):
                patch_vlc_contrib.drop_tiger_on_windows(Path(root))
            text = rules.read_text()
            self.assertTrue(text.startswith('ifndef HAVE_WIN32'))
            self.assertEqual(text.count('ifndef HAVE_WIN32'), 1)
            self.assertTrue(text.endswith('endif\nendif\n'))


class XcbRecipeTest(unittest.TestCase):
    def recipes(self, root, old_commands=''):
        proto = root / 'contrib/src/xcb-proto/rules.mak'
        client = root / 'contrib/src/xcb/rules.mak'
        proto.parent.mkdir(parents=True)
        client.parent.mkdir(parents=True)
        proto.write_text('.xcb-proto: xcb-proto\n'
                         '\t$(MAKEBUILDDIR)\n\t$(MAKECONFIGURE)\n'
                         '\t+$(MAKEBUILD)\n\t+$(MAKEBUILD) install\n\ttouch $@\n')
        client.write_text('.xcb: libxcb\n' + old_commands +
                          '\t$(MAKEBUILDDIR)\n\t$(MAKECONFIGURE) $(XCBCONF)\n'
                          '\t+$(MAKEBUILD)\n\t+$(MAKEBUILD) install\n\ttouch $@\n')
        return proto, client

    def test_clean_and_historical_recipes_are_idempotent(self):
        for old in ['', patch_vlc_contrib.XCB_TAB_FIX,
                    patch_vlc_contrib.XCB_TAB_FIX + patch_vlc_contrib.XCB_BAD_TAB_FIX]:
            with self.subTest(old=old), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                proto, client = self.recipes(root, old)
                patch_vlc_contrib.patch_xcb(root)
                first = proto.read_bytes(), client.read_bytes()
                patch_vlc_contrib.patch_xcb(root)
                self.assertEqual(first, (proto.read_bytes(), client.read_bytes()))
                self.assertEqual(client.read_text().count('expandtabs(8)'), 1)
                self.assertNotIn(patch_vlc_contrib.XCB_BAD_TAB_FIX, client.read_text())
                self.assertEqual(proto.read_text().count('$(RECONF)'), 1)
                self.assertLess(proto.read_text().index('$(RECONF)'),
                                proto.read_text().index('$(MAKECONFIGURE)'))

    def test_generated_make_recipes_execute_and_keep_pkgconfig_variables_literal(self):
        import subprocess
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proto, client = self.recipes(root, patch_vlc_contrib.XCB_BAD_TAB_FIX)
            patch_vlc_contrib.patch_xcb(root)
            (root / 'xcb-proto').mkdir()
            generator = root / 'libxcb/src/c_client.py'
            generator.parent.mkdir(parents=True)
            generator.write_text('def value():\n\tfirst = 1\n        return first\n')
            prefix = root / 'prefix'
            pc = prefix / 'lib/pkgconfig/xcb-proto.pc'
            pc.parent.mkdir(parents=True)
            pc.write_text('prefix=/sdk\npythondir=${PYTHON_PREFIX}/lib\nother=${OTHER}\n')
            makefile = root / 'Makefile'
            makefile.write_text('RECONF = touch reconf-ran\n'
                                'MAKEBUILDDIR = true\nMAKECONFIGURE = true\n'
                                'MAKEBUILD = true\nPREFIX = ' + str(prefix) + '\n' +
                                proto.read_text() + '\n' + client.read_text())
            subprocess.run(['make', '-f', str(makefile), '.xcb-proto', '.xcb'],
                           cwd=root, check=True, capture_output=True, text=True)
            self.assertTrue((root / 'reconf-ran').exists())
            self.assertEqual(pc.read_text(), 'prefix=/sdk\npythondir=${prefix}/lib\nother=${OTHER}\n')
            self.assertNotIn('\t', generator.read_text())
            compile(generator.read_text(), str(generator), 'exec')

    def test_unknown_recipe_fails_before_writing_either_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proto, client = self.recipes(root)
            client.write_text('.changed-upstream: source\n\ttouch $@\n')
            first = proto.read_bytes(), client.read_bytes()
            with self.assertRaisesRegex(RuntimeError, 'Unrecognized XCB'):
                patch_vlc_contrib.patch_xcb(root)
            self.assertEqual(first, (proto.read_bytes(), client.read_bytes()))


if __name__ == '__main__':
    unittest.main()
