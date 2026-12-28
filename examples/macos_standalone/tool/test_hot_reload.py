"""Opt-in Apple Silicon smoke test. Run after dart pub get in the example."""
from pathlib import Path
import queue
import re
import shutil
import subprocess
import tempfile
import threading
import time
import unittest


EXAMPLE = Path(__file__).resolve().parents[1]


class HotReloadTest(unittest.TestCase):
    def test_reload_on_save(self):
        # A sibling keeps all relative package paths valid. Never edit the user's files.
        with tempfile.TemporaryDirectory(dir=EXAMPLE.parent) as tmp:
            root = Path(tmp)
            shutil.copytree(EXAMPLE / 'bin', root / 'bin')
            (root / 'tool').mkdir()
            shutil.copyfile(EXAMPLE / 'tool/Info.plist', root / 'tool/Info.plist')
            # Exercise watching the local path dependency, including atomic saves.
            shared = EXAMPLE.parent / 'stress_scenes'
            shutil.copytree(shared / 'lib', root / 'stress_scenes/lib')
            shutil.copyfile(shared / 'pubspec.yaml', root / 'stress_scenes/pubspec.yaml')
            pubspec = (EXAMPLE / 'pubspec.yaml').read_text()
            (root / 'pubspec.yaml').write_text(pubspec.replace('../stress_scenes', 'stress_scenes'))
            subprocess.run(['dart', 'pub', 'get', '--offline'], cwd=root, check=True)
            cache = EXAMPLE / '.dart_tool/flutter_zero'
            cache.mkdir(exist_ok=True, parents=True)
            (root / '.dart_tool/flutter_zero').symlink_to(cache)
            source = root / 'stress_scenes/lib/orrery.dart'
            code = source.read_text().replace('  void animate(double seconds) {', '''
  int ticks = 0;
  void animate(double seconds) {
    if (++ticks % 20 == 0) print('original $ticks ${identityHashCode(this)}');''')
            source.write_text(code)
            with subprocess.Popen(
                ['dart', 'run', 'bin/main.dart', '--hot', '--frames=2400'], cwd=root,
                text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            ) as session:
                output = queue.Queue()
                def read():
                    for line in session.stdout:
                        print(line, end='')
                        output.put(line)
                    output.put(None)

                def expect(pattern, timeout=30):
                    deadline = time.monotonic() + timeout
                    while True:
                        line = output.get(timeout=max(0, deadline - time.monotonic()))
                        self.assertIsNotNone(line, f'App exited before {pattern}')
                        match = re.search(pattern, line)
                        if match:
                            return match

                threading.Thread(target=read, daemon=True).start()
                try:
                    expect('Hot reload ready', timeout=180)
                    before = expect(r'original (\d+) (\d+)')
                    source.write_text(code + '\ninvalid code !!!!\n')
                    expect('Compilation failed')
                    expect('original ')
                    replacement = source.with_suffix('.tmp')
                    replacement.write_text(code.replace('original', 'changed'))
                    replacement.replace(source)
                    expect('Reloaded in')
                    after = expect(r'changed (\d+) (\d+)')
                    self.assertEqual(before[2], after[2])
                    self.assertGreater(int(after[1]), int(before[1]))
                finally:
                    if session.poll() is None:
                        session.stdin.write('q')
                        session.stdin.flush()
                        try:
                            session.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            session.terminate()
                self.assertEqual(session.wait(), 0)


if __name__ == '__main__':
    unittest.main()
