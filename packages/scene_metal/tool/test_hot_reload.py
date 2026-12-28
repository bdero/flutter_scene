"""Run with python3 -B -m unittest discover -s packages/scene_metal/tool."""
from io import StringIO
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from hot_reload import Compiler, Sources, Watcher, reload_code


class SourcesTest(unittest.TestCase):
    def test_edit_replace_delete_recreate_and_ignore_cached_packages(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / 'a file.dart'
            src.write_text('foo')
            files = Sources()
            files.cache = root / 'cache'
            files.add(src.as_uri())
            files.add((files.cache / 'other.dart').as_uri())
            self.assertEqual(list(files.files), [src.as_uri()])
            self.assertFalse(files.changes())
            src.write_text('different')
            self.assertEqual(files.changes(), {src.as_uri()})
            other = root / 'new'
            other.write_text('different')
            other.replace(src)
            self.assertEqual(files.changes(), {src.as_uri()})
            src.unlink()
            self.assertEqual(files.changes(), {src.as_uri()})
            src.write_text('fixed')
            self.assertEqual(files.changes(), {src.as_uri()})
            self.assertFalse(files.changes())


class WatcherTest(unittest.TestCase):
    def test_batch_quiet_interval_and_manual_flush(self):
        saves = iter([{'a'}, {'a', 'b'}, set(), set(), {'c'}, {'d'}, set()])
        watcher = Watcher(SimpleNamespace(changes=lambda: next(saves)))
        self.assertFalse(watcher.poll())
        self.assertFalse(watcher.poll())
        self.assertEqual(watcher.poll(), {'a', 'b'})
        self.assertFalse(watcher.poll())
        self.assertFalse(watcher.poll())
        self.assertEqual(watcher.poll(force=True), {'c', 'd'})
        self.assertFalse(watcher.poll())


class ReloadTest(unittest.TestCase):
    @patch('hot_reload.rpc')
    def test_reject_diagnostics_then_vm_rejection_then_accept(self, rpc):
        process = SimpleNamespace(stdin=StringIO(), stdout=StringIO(
            'result a\na\na delta 1\nresult b\nb\n'
            'result c\nc\nc delta 0\nresult d\nd\n'
            'result e\ne\ne delta 0\n'))
        compiler = Compiler(process)
        rpc.side_effect = [{'success': False}, {'success': True}]
        with patch('sys.stdout', new=StringIO()):
            for uri in ['file:///a.dart', 'file:///b.dart', 'file:///c.dart']:
                reload_code(compiler, None, 'test', Path('/delta'), {uri})
        self.assertEqual(rpc.call_count, 2)
        commands = process.stdin.getvalue().splitlines()
        self.assertEqual(commands.count('reject'), 2)
        self.assertEqual(commands.count('file:///a.dart'), 3)
        self.assertEqual(commands[-1], 'accept')
        self.assertFalse(compiler.pending)
