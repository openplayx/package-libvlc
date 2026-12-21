import http.server
import os
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path

HOST_BIN = Path(__file__).resolve().parent / 'host-bin'


class Handler(http.server.BaseHTTPRequestHandler):
    hits = {}

    def do_GET(self):
        count = self.hits[self.path] = self.hits.get(self.path, 0) + 1
        ok = self.path == '/ok' or (self.path == '/flaky' and count > 1)
        self.send_response(200 if ok else 503 if self.path == '/flaky' else 404)
        self.end_headers()
        self.wfile.write(b'archive' if ok else b'error page')

    def log_message(self, *args):
        pass


@unittest.skipIf(os.name == 'nt', 'POSIX build hosts only')
class HostCurlTest(unittest.TestCase):
    def setUp(self):
        Handler.hits = {}
        self.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.base = f'http://127.0.0.1:{self.server.server_port}'
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.out = Path(self.temp.name) / 'archive.tar.gz'
        self.env = dict(os.environ, PATH=f'{HOST_BIN}:{os.environ["PATH"]}', NO_PROXY='*', no_proxy='*')

    def curl(self, path, retry='1'):
        return subprocess.run(['curl', '-sS', '-f', '-L', '--retry', retry, '--output', str(self.out),
                               '--', self.base + path], env=self.env, capture_output=True).returncode

    def test_missing_file_fails_after_the_retries(self):
        self.assertEqual(self.curl('/missing'), 22)
        self.assertEqual(Handler.hits['/missing'], 2)
        self.assertFalse(self.out.exists())

    def test_temporary_failure_is_retried(self):
        self.assertEqual(self.curl('/flaky'), 0)
        self.assertEqual(self.out.read_bytes(), b'archive')

    def test_make_rule_falls_back_to_the_upstream_url(self):
        # Same shape as download_pkg in VLC's extras/tools/tools.mak.
        makefile = Path(self.temp.name) / 'Makefile'
        makefile.write_text(
            'download = curl -f -L --retry 1 --output "$@" -- "$(1)"\n'
            f'archive.tar.gz:\n\t$(call download,{self.base}/missing) || ( $(call download,{self.base}/ok) )\n')
        subprocess.run(['make', '-C', self.temp.name, 'archive.tar.gz'], env=self.env, check=True, capture_output=True)
        self.assertEqual(self.out.read_bytes(), b'archive')


if __name__ == '__main__':
    unittest.main()
