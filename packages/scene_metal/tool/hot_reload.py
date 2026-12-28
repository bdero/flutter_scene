"""Flutter Zero debug runner. All compilation and VM traffic stays local."""
from contextlib import contextmanager
import http.client
import json
import os
from pathlib import Path
import queue
import re
import select
import shutil
import subprocess
import sys
import termios
import threading
import time
import tty
from urllib.parse import unquote, urlencode, urlsplit
import uuid


@contextmanager
def child(command, **options):
    process = subprocess.Popen(command, text=True, **options)
    try:
        yield process
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        if process.stdout:
            process.stdout.close()
        if process.stdin:
            process.stdin.close()


def stamp(path):
    try:
        info = path.stat()
        return info.st_ino, info.st_size, info.st_mtime_ns
    except FileNotFoundError:
        return None


class Sources:
    """Track local Dart imports reported by the front end, including path packages."""

    def __init__(self):
        self.files = {}
        self.cache = Path(os.environ.get('PUB_CACHE', '~/.pub-cache')).expanduser()

    def add(self, uri):
        path = Path(unquote(urlsplit(uri).path))
        if path.suffix == '.dart' and self.cache not in path.parents and uri not in self.files:
            self.files[uri] = (path, stamp(path))

    def changes(self):
        changed = set()
        for uri, (path, previous) in self.files.items():
            current = stamp(path)
            if previous != current:
                changed.add(uri)
                self.files[uri] = (path, current)
        return changed


class Watcher:
    """Combine rapid edits into one delta after a quiet polling interval."""

    def __init__(self, sources):
        self.sources = sources
        self.edits = set()

    def poll(self, force=False):
        changed = self.sources.changes()
        self.edits.update(changed)
        if changed and not force:
            return set()
        ready, self.edits = self.edits, set()
        return ready


class Compiler:
    """Keep the front end's accepted state in sync with the running isolate."""

    def __init__(self, process):
        self.process = process
        self.sources = Sources()
        self.pending = set()

    def send(self, command):
        print(command, file=self.process.stdin, flush=True)

    def compile(self, changed=None):
        if changed is None:
            self.send('compile ' + Path('bin/main.dart').resolve().as_uri())
        else:
            self.pending.update(changed)
            key = str(uuid.uuid4())
            self.send('\n'.join(['recompile ' + key, *sorted(self.pending), key]))
        boundary = None
        for line in self.process.stdout:
            line = line.rstrip('\n')
            if line.startswith('result '):
                boundary = line.split()[1]
            elif boundary and line.startswith(boundary + ' '):
                return line.rsplit(' ', 1)[-1] == '0'
            elif line.startswith('+file:'):
                self.sources.add(line[1:])
            elif line.startswith('-file:'):
                self.sources.files.pop(line[1:], None)
            elif line != boundary:
                print(line, flush=True)
        raise RuntimeError('Flutter Zero compiler exited unexpectedly.')

    def accept(self):
        self.send('accept')
        self.pending.clear()

    def reject(self):
        # The reject response has its own boundary and no output file.
        self.send('reject')
        boundary = None
        for line in self.process.stdout:
            if line.startswith('result '):
                boundary = line.split()[1]
            elif line.strip() == boundary:
                return
        raise RuntimeError('Could not roll back the incremental compiler.')


def relay_output(stream, services):
    for line in stream:
        match = re.search(r'http://127\.0\.0\.1:[0-9]+/[a-zA-Z0-9_=-]+/', line)
        if match:
            # Keep the VM service capability out of the console log.
            services.put(urlsplit(match.group()))
        else:
            print(line, end='', flush=True)


def rpc(service, method, **params):
    connection = http.client.HTTPConnection('127.0.0.1', service.port, timeout=10)
    try:
        connection.request('GET', service.path + method + '?' + urlencode(params))
        reply = json.load(connection.getresponse())
    finally:
        connection.close()
    if 'error' in reply:
        raise RuntimeError(reply['error']['message'])
    return reply['result']


def reload_code(compiler, service, isolate, delta, changed):
    start = time.monotonic()
    if not compiler.compile(changed):
        compiler.reject()
        print('Compilation failed. Keeping the last working code.', flush=True)
        return
    report = rpc(service, 'reloadSources', isolateId=isolate, rootLibUri=delta.as_uri())
    if not report.get('success'):
        compiler.reject()
        print('Reload rejected.', report.get('notices', ''), 'Press R to restart.', flush=True)
        return
    compiler.accept()
    print(f'Reloaded in {(time.monotonic() - start) * 1000:.0f} ms.', flush=True)


@contextmanager
def keyboard():
    settings = termios.tcgetattr(sys.stdin) if sys.stdin.isatty() else None
    try:
        if settings:
            tty.setcbreak(sys.stdin.fileno())
        yield
    finally:
        if settings:
            termios.tcsetattr(sys.stdin, termios.TCSADRAIN, settings)


def session(app, compiler, delta, watch):
    services = queue.Queue()
    threading.Thread(target=relay_output, args=(app.stdout, services), daemon=True).start()
    deadline = time.monotonic() + 30
    while app.poll() is None:
        try:
            service = services.get(timeout=.1)
            break
        except queue.Empty:
            if time.monotonic() >= deadline:
                raise RuntimeError('Timed out waiting for the local Dart VM service.')
    else:
        return app.returncode
    while app.poll() is None:
        isolates = rpc(service, 'getVM')['isolates']
        if isolates:
            isolate = isolates[0]['id']
            break
        if time.monotonic() >= deadline:
            raise RuntimeError('The debug VM has no running app isolate.')
        time.sleep(.05)
    else:
        return app.returncode
    watcher = Watcher(compiler.sources)
    mode = 'watching local Dart files' if watch else 'manual mode'
    print(f'Hot reload ready ({mode}). r reload • R restart • q quit', flush=True)
    inputs = [sys.stdin]
    with keyboard():
        while app.poll() is None:
            readable, _, _ = select.select(inputs, [], [], .2)
            key = os.read(sys.stdin.fileno(), 1) if readable else None
            if key == b'':
                inputs.clear()
            elif key == b'q':
                return 0
            elif key == b'R':
                return None
            manual = key == b'r'
            if watch or manual:
                changes = watcher.poll(force=manual)
                if changes or (manual and compiler.pending):
                    reload_code(compiler, service, isolate, delta, changes)
                elif manual:
                    print('No Dart changes.', flush=True)
    return app.returncode


def run(cache, native, binary, args):
    watch = '--no-watch' not in args
    if not watch:
        args.remove('--no-watch')
    assets = binary.parents[1] / 'Resources/flutter_assets'
    shutil.copyfile(cache / 'vm_isolate_snapshot.bin', assets / 'vm_snapshot_data')
    shutil.copyfile(cache / 'isolate_snapshot.bin', assets / 'isolate_snapshot_data')
    delta = native.parent / 'delta.dill'
    command = [
        cache / 'dartaotruntime', cache / 'frontend_server_aot.dart.snapshot',
        '--sdk-root', str(cache / 'flutter_patched_sdk') + '/',
        '--target=flutter', '--incremental', '--no-link-platform',
        '--packages', '.dart_tool/package_config.json', '--native-assets', native,
        '--output-dill', assets / 'kernel_blob.bin', '--output-incremental-dill', delta,
    ]
    while True:
        print('Compiling the debug app…', flush=True)
        with child(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as frontend:
            compiler = Compiler(frontend)
            if not compiler.compile():
                return 1
            compiler.accept()
            with child([binary, *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       stdin=subprocess.DEVNULL) as app:
                status = session(app, compiler, delta, watch)
            if status is not None:
                return status
