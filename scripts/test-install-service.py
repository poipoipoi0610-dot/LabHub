"""Exercise installation lifecycle using a stub service manager; never install a real service."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest


@unittest.skipUnless(sys.platform == "darwin", "macOS LaunchAgent installer")
class MacCollectorInstallerTest(unittest.TestCase):
    def test_collector_requires_only_binary_and_preserves_other_services(self):
        installer = Path(__file__).with_name("install-service.sh")
        with tempfile.TemporaryDirectory(prefix="labhub installer & ") as temporary:
            root = Path(temporary)
            manager = root / "launchctl"
            manager.write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "$LABHUB_CALL_LOG"\n')
            manager.chmod(0o700)
            binary = root / "source binary"
            binary.write_text("#!/bin/sh\nexit 0\n")
            binary.chmod(0o700)
            log = root / "calls"
            environment = dict(os.environ, HOME=str(root), LABHUB_CALL_LOG=str(log),
                               PATH=str(root) + os.pathsep + os.environ["PATH"])
            def invoke(*args):
                subprocess.run(["bash", str(installer), *map(str, args)], env=environment,
                               check=True, stdout=subprocess.DEVNULL)
            invoke("collector", binary)
            state = root / "Library/Application Support/LabHub/collector"
            service = root / "Library/LaunchAgents/io.labhub.collector.plist"
            with service.open("rb") as plist:
                entry = plistlib.load(plist)
            self.assertEqual(entry["ProgramArguments"], [str(state / "labhub"), "collector"])
            self.assertEqual(entry["Label"], "io.labhub.collector")
            self.assertFalse((state / "config.json").exists())
            invoke("collector", state / "labhub")
            invoke("--uninstall", "collector")
            self.assertFalse(service.exists())
            self.assertEqual(log.read_text().splitlines(), ["bootstrap", "bootout", "bootstrap", "bootout"])


@unittest.skipUnless(sys.platform == "linux", "Linux user-service installer")
class ServiceInstallerTest(unittest.TestCase):
    def test_private_install_update_uninstall_and_conflict(self):
        installer = Path(__file__).with_name("install-service.sh")
        with tempfile.TemporaryDirectory(prefix="labhub-installer-") as temporary:
            root = Path(temporary)
            # These characters require different quoting in argv, systemd, and paths.
            data = root / 'data with spaces $dollar %percent "quote'
            configuration = root / "config"
            mocks = root / "mocks"
            mocks.mkdir()
            manager = mocks / "systemctl"
            manager.write_text("#!/bin/sh\nexit 0\n")
            manager.chmod(0o700)
            binary = root / "source executable"
            binary.write_text("#!/bin/sh\nexit 0\n")
            binary.chmod(0o700)
            config = root / "source config.json"
            config.write_text('{"interval_seconds":15}\n')
            environment = dict(os.environ, XDG_DATA_HOME=str(data), XDG_CONFIG_HOME=str(configuration))
            environment["PATH"] = f"{mocks}{os.pathsep}{environment['PATH']}"

            def invoke(*arguments):
                return subprocess.run(["bash", str(installer), *map(str, arguments)], env=environment, text=True, capture_output=True)

            result = invoke("agent", binary, config)
            self.assertEqual(result.returncode, 0, result.stderr)
            state = data / "labhub" / "agent"
            unit = configuration / "systemd" / "user" / "labhub-agent.service"
            self.assertEqual((state / "config.json").read_bytes(), config.read_bytes())
            self.assertEqual((state / "config.json").stat().st_mode & 0o777, 0o600)
            self.assertEqual(state.stat().st_mode & 0o777, 0o700)
            if shutil.which("systemd-analyze"):
                runtime = root / "runtime"
                runtime.mkdir(mode=0o700)
                verify_environment = dict(environment, XDG_RUNTIME_DIR=str(runtime))
                checked = subprocess.run(["systemd-analyze", "--user", "verify", "--man=no", "--generators=no", str(unit)], env=verify_environment, text=True, capture_output=True)
                self.assertEqual(checked.returncode, 0, checked.stderr)
            # Reinstalling from the installed files must not truncate them.
            result = invoke("agent", state / "labhub", state / "config.json")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((state / "config.json").read_bytes(), config.read_bytes())
            result = invoke("--uninstall", "agent")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(unit.exists())
            self.assertTrue((state / "config.json").exists())
            # An unrelated same-name unit must survive without being replaced.
            unit.write_text("[Unit]\nDescription=Unrelated service\n")
            original = unit.read_bytes()
            result = invoke("agent", binary, config)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(unit.read_bytes(), original)
            result = invoke("--uninstall", "agent")
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(unit.read_bytes(), original)


if __name__ == "__main__":
    unittest.main()
