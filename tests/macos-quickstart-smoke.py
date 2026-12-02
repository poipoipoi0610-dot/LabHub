"""Run the Mac toolkit launcher against an isolated port and config directory.

    python3 tests/macos-quickstart-smoke.py /path/to/labhub
"""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.request


@contextmanager
def launch(command, port, root):
    # Suppress terminal output because the launcher displays its viewer token.
    proc = subprocess.Popen(
        [str(command), str(port)], cwd=command.parent.parent,
        env={**os.environ, "LABHUB_QUICKSTART_ROOT": str(root)},
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    try:
        yield proc
    finally:
        try:
            if proc.poll() is None:
                proc.terminate()
            proc.wait(timeout=10)
            os.killpg(proc.pid, 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError("The launcher left a child running after exit")
        finally:
            # On failure, terminate only processes belonging to this test.
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.wait(timeout=5)


def wait_online(proc, config, port, previous_sample=None):
    http = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise AssertionError("Launcher stopped before the first device came online")
        try:
            token = json.loads(config.read_text())["viewer_token"]
            req = urllib.request.Request(
                f"http://127.0.0.1:{port}/api/devices?history=0",
                headers={"Authorization": "Bearer " + token},
            )
            with http.open(req, timeout=2) as response:
                fleet = json.load(response)
            if fleet["devices"]:
                device, = fleet["devices"]
                assert not fleet["demo"] and device["id"] == "my-mac"
                if device["status"] == "online":
                    sample = device["snapshot"]
                    assert sample["memory"]["total"] > 0
                    if sample["timestamp"] != previous_sample:
                        return sample["timestamp"]
        except (FileNotFoundError, ConnectionError, urllib.error.URLError):
            pass
        time.sleep(0.2)
    raise AssertionError("Timed out waiting for live device data")


def check(binary, directory):
    # Finder opens the .command from a directory that may contain spaces.
    package = directory / "LabHub Mac Toolkit"
    package.mkdir()
    source = binary.with_name("Start LabHub.command")
    if not source.is_file():
        source = Path(__file__).resolve().parents[1] / "macos" / "Start LabHub.command"
    command = Path(shutil.copy2(source, package))
    shutil.copy2(binary, package / "labhub")
    root = directory / "Application Support" / "LabHub"
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    config = root / f"Quickstart-{port}" / "hub.json"

    with launch(command, port, root) as first:
        timestamp = wait_online(first, config, port)
        original = config.read_bytes()
        with launch(command, port, root) as duplicate:
            assert duplicate.wait(timeout=10) != 0, "Duplicate launch should report that the port is busy"
        wait_online(first, config, port)
        assert config.read_bytes() == original
    with launch(command, port, root) as restarted:
        wait_online(restarted, config, port, previous_sample=timestamp)
        assert config.read_bytes() == original
    print("PASS · first device online · concurrent launch · clean exit · persistent pairing and fresh data")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="labhub-first-run-") as temp:
        check(args.binary.resolve(strict=True), Path(temp))
