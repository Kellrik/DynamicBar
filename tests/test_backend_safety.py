"""Defensive backend regression checks against local fixtures and mocks."""
import errno
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import zipfile
import tarfile

from test_system import m


class BackendSafetyTests(unittest.TestCase):
    def test_output_name_and_exclusive_file_publication(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            original = root / "é space.png"
            original.write_bytes(b"original")
            (root / "é space.jpg").symlink_to(root / "absent")
            target = m.finder_unique(original.with_suffix(".jpg"))
            self.assertEqual(target.name, "é space (1).jpg")
            target.write_bytes(b"existing")
            with self.assertRaises(FileExistsError):
                m.finder_publish(original, target)
            self.assertEqual(target.read_bytes(), b"existing")
            self.assertEqual(original.read_bytes(), b"original")

    def test_unsafe_archives_are_rejected_without_publication(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            bad_zip = root / "paths.zip"
            with zipfile.ZipFile(bad_zip, "w") as archive:
                archive.writestr("sample.txt", b"sample")
                archive.writestr(str(root / "outside.txt"), b"sample")
            with self.assertRaisesRegex(ValueError, "Unsafe archive path"):
                m.finder_extract(bad_zip)
            self.assertFalse((root / "paths").exists())
            self.assertFalse((root / "outside.txt").exists())

            bad_tar = root / "links.tar"
            with tarfile.open(bad_tar, "w") as archive:
                entry = tarfile.TarInfo("linked")
                entry.type = tarfile.SYMTYPE
                entry.linkname = "sample.txt"
                archive.addfile(entry)
            with self.assertRaisesRegex(ValueError, "links or special files"):
                m.finder_extract(bad_tar)
            self.assertFalse((root / "links").exists())

    @unittest.skipUnless(sys.platform == "darwin", "requires macOS exclusive rename")
    def test_extract_publishes_a_complete_directory(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            archive = root / "documents.zip"
            with zipfile.ZipFile(archive, "w") as output:
                output.writestr("samples/é space.txt", b"sample")
            existing = root / "documents"
            existing.mkdir()
            target = m.finder_extract(archive)
            self.assertEqual(target.name, "documents (1)")
            self.assertEqual((target / "samples/é space.txt").read_bytes(), b"sample")
            self.assertEqual(list(existing.iterdir()), [])
            with self.assertRaises(OSError) as exc:
                m.exclusive_rename(target, existing)
            self.assertEqual(exc.exception.errno, errno.EEXIST)

    def test_history_uses_newlines_rejects_controls_and_deduplicates(self):
        with TemporaryDirectory() as folder:
            history = Path(folder) / "test-history"
            history.write_bytes(b"git status\nprintf example\x1cignored\nopen sample\n"
                                b": 123:0;git status\nread api_key\nline\\\nskip me\n")
            self.assertEqual(m.history_rows(history), ["git status", "open sample"])

    def test_serial_worker_replies_after_invalid_json_shapes(self):
        with TemporaryDirectory() as folder:
            # Stub pyserial so the worker never enumerates or opens a real device.
            path = Path(folder)
            (path / "serial" / "tools").mkdir(parents=True)
            (path / "serial" / "__init__.py").write_text("class SerialException(Exception): pass\n")
            (path / "serial" / "tools" / "list_ports.py").write_text("def comports(): return []\n")
            result = subprocess.run(
                [sys.executable, "-B", m.__file__, "serial-worker"],
                input="[]\nnull\n{}\n{\"op\":\"clear\"}\n", text=True, capture_output=True,
                env={**os.environ, "PYTHONPATH": folder}, timeout=5, check=True,
            )
            replies = [json.loads(line) for line in result.stdout.splitlines()]
            self.assertEqual(len(replies), 4)
            self.assertIn("JSON object", replies[0]["error"])
            self.assertIn("JSON object", replies[1]["error"])
            self.assertIn("Unknown serial operation", replies[2]["error"])
            self.assertEqual(replies[3]["error"], "")

    def test_serial_discovery_combines_backend_and_fallback(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "cu.fixture").touch()
            (root / "cu.debug-console").touch()
            serial_ports = SimpleNamespace(comports=Mock(return_value=[
                SimpleNamespace(device="/dev/cu.mock", description="Fixture"),
            ]))
            rows = m.discover_serial_ports(serial_ports, root)
            self.assertEqual({item["path"]: item["name"] for item in rows},
                             {"/dev/cu.mock": "Fixture", str(root / "cu.fixture"): "cu.fixture"})

    def test_actions_degrade_without_optional_tools(self):
        with TemporaryDirectory() as folder, patch.object(m, "finder_tool", return_value=None):
            sample = Path(folder) / "video.mp4"
            sample.touch()
            self.assertEqual(m.finder_formats(sample), [])
            self.assertEqual(m.project_actions({"path": ""}, "Rust", folder), {})

    def test_process_identity_rejects_nonfinite_or_reused_pid(self):
        shell = {"running": True, "pid": 200, "started": 1, "tty": "/dev/ttys001"}
        process = Mock(pid=201)
        process.create_time.return_value = 2
        with patch.object(m, "command_processes", return_value=[process]) as processes:
            self.assertIn("error", m.process_signal(shell, ["terminate", "201", "nan", "200", "1"]))
            processes.assert_not_called()
            self.assertIn("error", m.process_signal(shell, ["terminate", "201", "3", "200", "1"]))
            process.send_signal.assert_not_called()

    def test_git_checks_session_again_before_mutation(self):
        shell = {"running": False, "pid": 200, "cwd": "/fixture"}
        with (
            patch.object(m, "tty", side_effect=["/dev/ttys001", "/dev/ttys002"]),
            patch.object(m, "state", return_value=shell),
            patch.object(m, "git", return_value={"root": "/fixture"}),
            patch.object(m, "checked_git") as git_command,
        ):
            result = m.workspace(["push", "/dev/ttys001", "/fixture", "/fixture"])
            self.assertIn("Session or prompt changed", result["error"])
            git_command.assert_not_called()

    def test_editor_rejects_symlink_to_a_different_socket(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            nvim = root / "nvim"
            nvim.mkdir()
            other = root / "other.sock"
            other.touch()
            expected = nvim / "ttys001-200.sock"
            expected.symlink_to(other)
            (nvim / "ttys001-200.json").write_text(json.dumps({
                "pid": 200, "tty": "ttys001", "buf": 1, "socket": str(expected),
            }))
            original_stat = Path.stat

            def stat_with_socket(path, *, follow_symlinks=True):
                if path == expected and follow_symlinks:
                    return SimpleNamespace(st_mode=stat.S_IFSOCK, st_uid=os.getuid())
                return original_stat(path, follow_symlinks=follow_symlinks)

            with (
                patch.object(m, "ROOT", root / "terminal"),
                patch.object(m, "run", side_effect=["ttys001", "S+"]),
                patch.object(Path, "stat", stat_with_socket),
            ):
                self.assertIsNone(m.nvim_state("/dev/ttys001"))
