import tempfile
from pathlib import Path
import unittest

from patch_vlc_vmem import patch


class VmemPatchTest(unittest.TestCase):
    def test_visible_dimensions_are_set_before_callback_and_patch_is_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / 'modules/video_output/vmem.c'
            path.parent.mkdir(parents=True)
            path.write_text('    if (setup != NULL) {\n        char chroma[5];\n'
                            '        setup(&fmt.i_width, &fmt.i_height);\n    }\n')
            patch(root)
            result = path.read_text()
            self.assertLess(result.index('fmt.i_width = fmt.i_visible_width;'),
                            result.index('setup(&fmt.i_width'))
            self.assertLess(result.index('fmt.i_height = fmt.i_visible_height;'),
                            result.index('setup(&fmt.i_width'))
            patch(root)
            self.assertEqual(path.read_text(), result)

    def test_unknown_upstream_source_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / 'modules/video_output/vmem.c'
            path.parent.mkdir(parents=True)
            path.write_text('changed upstream implementation')
            with self.assertRaises(RuntimeError):
                patch(root)
            self.assertEqual(path.read_text(), 'changed upstream implementation')


if __name__ == '__main__':
    unittest.main()
