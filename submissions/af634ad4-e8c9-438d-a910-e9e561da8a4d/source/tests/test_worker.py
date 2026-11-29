"""Real macOS integration tests: compile the worker and observe pmset assertions.

Catches ready-before-acquire, wrong assertion type, exiting on ordinary input,
missing EOF cleanup, and orphan assertions after termination. No mocks.
"""
import os
from pathlib import Path
import re
import select
import subprocess
import tempfile
import time
import unittest


class WorkerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix='keep-awake-test-')
        cls.worker = Path(os.environ.get('KEEP_AWAKE_WORKER', str(Path(cls.temp.name) / 'worker')))
        if 'KEEP_AWAKE_WORKER' not in os.environ:
            source = Path(__file__).resolve().parents[1] / 'native' / 'main.swift'
            subprocess.run(['xcrun', 'swiftc', '-target', 'arm64-apple-macosx15.0',
                            str(source), '-o', str(cls.worker)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def start_worker(self):
        process = subprocess.Popen([str(self.worker)], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(self.cleanup_worker, process)
        readable, _, _ = select.select([process.stdout], [], [], 5)
        self.assertTrue(readable, 'worker never became ready')
        self.assertEqual(process.stdout.read(1), b'R', 'worker failed before ready')
        self.assertIsNone(process.poll(), 'worker exited while enabled')
        return process

    @staticmethod
    def cleanup_worker(process):
        if process.poll() is None:
            process.kill()
        process.wait(timeout=5)
        for stream in (process.stdin, process.stdout, process.stderr):
            stream.close()

    @staticmethod
    def assertions(pid):
        output = subprocess.check_output(['/usr/bin/pmset', '-g', 'assertions'], text=True)
        # Limit observations to this worker; do not expose other apps' assertions.
        return '\n'.join(line for line in output.splitlines()
                         if re.match(r'\s*pid\s+' + str(pid) + r'\(', line))

    def assert_released(self, process):
        deadline = time.monotonic() + 3
        while self.assertions(process.pid) and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertEqual(self.assertions(process.pid), '', 'power assertion leaked')

    def test_ready_holds_system_idle_assertion_and_eof_releases(self):
        for _ in range(2):
            with self.subTest(cycle=_):
                process = self.start_worker()
                assertions = self.assertions(process.pid)
                self.assertIn('PreventUserIdleSystemSleep', assertions,
                              'ready worker must actually prevent idle system sleep')
                self.assertIn('PreventUserIdleDisplaySleep', assertions,
                              'enabled worker must also prevent idle display sleep')
                process.stdin.write(b'x')
                process.stdin.flush()
                time.sleep(0.1)
                self.assertIsNone(process.poll(), 'ordinary input must not stop worker')
                process.stdin.close()
                self.assertEqual(process.wait(timeout=5), 0)
                self.assert_released(process)

    def test_termination_releases_assertion(self):
        process = self.start_worker()
        self.assertIn('PreventUserIdleSystemSleep', self.assertions(process.pid))
        process.terminate()
        process.wait(timeout=5)
        self.assert_released(process)


if __name__ == '__main__':
    unittest.main(verbosity=2)
