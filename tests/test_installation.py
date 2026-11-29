"""Release lifecycle in a disposable tree with no BTT, pip or user-app calls."""
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

from test_release import ROOT


BUNDLE = "Dynamic Bar.btttouchbarplugin"


@unittest.skipUnless(sys.platform == "darwin", "requires macOS filesystem tools")
class InstallationTests(unittest.TestCase):
    def setUp(self):
        workspace = TemporaryDirectory(prefix="dynamicbar-test-")
        self.addCleanup(workspace.cleanup)
        base = Path(workspace.name)
        self.source = base / "Release Source"
        self.source.mkdir()
        for entry in ("scripts", "config"):
            shutil.copytree(ROOT / entry, self.source / entry)
        for file in ("install.sh", "rollback.sh", "uninstall.sh", "requirements.txt"):
            shutil.copy2(ROOT / file, self.source / file)
        self.home = base / "Temp Home"
        self.home.mkdir()
        self.root = self.home / ".config/btt"
        self.plugin = self.home / "Library/Application Support/BetterTouchTool/Plugins" / BUNDLE
        bin_dir = base / "bin"
        bin_dir.mkdir()
        self.env = {
            **os.environ, "HOME": str(self.home), "PATH": f"{bin_dir}:/usr/bin:/bin:/usr/sbin:/sbin",
            "DYNAMICBAR_PYTHON": str(bin_dir / "fixture-python"),
        }
        # Substitute only dependency preflight in the source fixture so CI needs no BTT.
        preflight = self.source / "install.sh"
        header = base / "BTTSwiftPluginHeader.h"
        header.touch()
        self.framework = base / "BTTPluginSupport.framework"
        self.framework.mkdir()
        preflight.write_text(preflight.read_text().replace(
            "/Applications/BetterTouchTool.app/Contents/Resources/BTTSwiftPluginHeader.h",
            f'"{header}"',
        ).replace(
            "/Applications/BetterTouchTool.app/Contents/Frameworks/BTTPluginSupport.framework",
            f'"{self.framework}"',
        ))
        for command in ("open", "xcode-select", "xcrun"):
            self.executable(bin_dir / command, "exit 0\n")
        self.executable(bin_dir / "pgrep", "exit 1\n")
        self.executable(bin_dir / "osascript", "exit 99\n")
        self.executable(bin_dir / "uname", 'if [ "$1" = "-s" ]; then echo Darwin; else echo arm64; fi\n')
        self.executable(bin_dir / "fixture-python", """
if [ "$1" = "-m" ] && [ "$2" = "venv" ]; then
  mkdir -p "$3/bin"
  printf '#!/bin/bash\nif [ "$FAIL_PIP" = 1 ] && [ "$1" = -m ]; then exit 42; fi\nexit 0\n' > "$3/bin/python3"
  chmod +x "$3/bin/python3"
fi
""")
        self.executable(bin_dir / "codesign", '''
case "${*: -1}" in
  "$HOME"/Library/*/Plugins/"Dynamic Bar.btttouchbarplugin")
    if [ "${FAIL_ACTIVATION:-0}" = 1 ]; then exit 43; fi ;;
esac
exit 0
''')
        self.fake_plist = base / "fixture.plist"
        self.fake_plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "local.dynamicbar.foundation"}))
        self.env["FIXTURE_PLIST"] = str(self.fake_plist)
        self.executable(self.source / "scripts/build-plugin.sh", '''
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
bundle="$root/cache/Dynamic Bar.btttouchbarplugin/Contents"
mkdir -p "$bundle/MacOS"
printf '%s\\n' "${FIXTURE_VERSION:-new}" > "$bundle/MacOS/DynamicBar"
cp "$FIXTURE_PLIST" "$bundle/Info.plist"
''')

    @staticmethod
    def executable(path, body):
        path.write_text("#!/bin/bash\n" + body)
        path.chmod(0o755)

    def run_release(self, script, *args, success=True, **env):
        result = subprocess.run(
            ["/bin/bash", str(self.source / script), *map(str, args)], cwd=self.source,
            env={**self.env, **env}, capture_output=True, text=True, timeout=15,
        )
        if success:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def active_backup(self):
        name = (self.root / ".dynamicbar-release").read_text().strip()
        return self.root / "backups" / name

    def test_missing_framework_stops_before_installation(self):
        self.framework.rmdir()
        result = self.run_release("install.sh", success=False)
        self.assertIn("BTTPluginSupport.framework is missing", result.stderr)
        self.assertFalse(self.root.exists())
        self.assertFalse((self.source / "cache").exists())

    def test_clean_install_and_uninstall_preserve_unmanaged_files(self):
        self.run_release("install.sh")
        self.assertTrue((self.root / "venv/bin/python3").is_file())
        self.assertTrue((self.plugin / "Contents/MacOS/DynamicBar").is_file())
        self.assertFalse((self.home / ".zshrc").exists())
        self.assertFalse((self.home / ".config/nvim").exists())
        unrelated = self.plugin.with_name("Other.btttouchbarplugin")
        unrelated.mkdir()
        modified = self.root / "scripts/terminal-hooks.zsh"
        modified.write_text("# local edit\n")
        self.run_release("uninstall.sh")
        self.assertFalse(self.plugin.exists())
        self.assertTrue(unrelated.is_dir())
        self.assertTrue(modified.is_file())
        self.assertTrue((self.root / "venv/bin/python3").is_file())

    def test_upgrade_and_rollback_restore_previous_release(self):
        self.run_release("install.sh", FIXTURE_VERSION="old")
        prior = self.active_backup()
        old_python = (self.root / "venv").resolve()
        width = self.root / "config/bar-width.txt"
        width.write_text("980\n")
        self.run_release("install.sh")
        current = self.active_backup()
        self.assertNotEqual(old_python, (self.root / "venv").resolve())
        self.assertEqual(width.read_text(), "980\n")
        self.run_release("rollback.sh", prior, success=False)
        self.run_release("rollback.sh", current)
        self.assertEqual((self.root / "venv").resolve(), old_python)
        self.assertEqual((self.plugin / "Contents/MacOS/DynamicBar").read_text(), "old\n")
        self.assertEqual(width.read_text(), "980\n")
        self.assertEqual(self.active_backup(), prior)

    def test_dependency_and_activation_failures_preserve_legacy_installation(self):
        self.run_release("install.sh", FIXTURE_VERSION="old")
        env = self.root / "venv"
        old_python = env.resolve()
        env.unlink()
        old_python.rename(env)
        prior = self.active_backup()
        pip = self.run_release("install.sh", success=False, FAIL_PIP="1")
        self.assertEqual(pip.returncode, 42)
        activation = self.run_release("install.sh", success=False, FAIL_ACTIVATION="1")
        self.assertIn("Activation failed", activation.stderr)
        self.assertEqual(self.active_backup(), prior)
        self.assertFalse(env.is_symlink())
        self.assertTrue((env / "bin/python3").is_file())
        self.assertEqual((self.plugin / "Contents/MacOS/DynamicBar").read_text(), "old\n")

    def test_clean_rollback_preserves_edited_config(self):
        self.run_release("install.sh")
        width = self.root / "config/bar-width.txt"
        width.write_text("980\n")
        self.run_release("rollback.sh", self.active_backup())
        self.assertEqual(width.read_text(), "980\n")
        self.assertFalse((self.root / "config/contexts.json").exists())
        self.assertFalse(self.plugin.exists())
        self.assertFalse((self.root / "venv").exists())
