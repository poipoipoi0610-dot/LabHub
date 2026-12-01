"""Exercise real Tailscale discovery and metrics for this machine only.

Run manually on a connected node with collector port 7332 free:
    python3 tests/tailscale-self-smoke.py /absolute/path/labhub
"""

import argparse
import contextlib
import json
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.request


@contextlib.contextmanager
def running(binary, args, directory):
    with tempfile.TemporaryFile() as log:
        process = subprocess.Popen([binary, *args], cwd=directory, stdout=log, stderr=log)
        try:
            yield process
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=6)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            if process.returncode not in (0, -15):
                log.seek(0)
                raise RuntimeError(log.read().decode(errors="replace").strip())


def wait_for(description, check, timeout=40):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            result = check()
            if result:
                return result
        except (urllib.error.URLError, ConnectionError):
            pass
        time.sleep(0.25)
    raise RuntimeError("Timed out waiting for " + description)


def exercise(binary, directory):
    subprocess.run([binary, "init", "--config", "hub.json"], cwd=directory,
                   stdout=subprocess.DEVNULL, check=True)
    config_path = directory / "hub.json"
    config = json.loads(config_path.read_text())
    token = config["viewer_token"]
    with socket.socket() as sock, socket.socket() as viewer_sock:
        sock.bind(("127.0.0.1", 0))
        viewer_sock.bind(("127.0.0.1", 0))
        addr = "127.0.0.1:" + str(sock.getsockname()[1])
        viewer_addr = "127.0.0.1:" + str(viewer_sock.getsockname()[1])
    config["viewer_listen"] = viewer_addr
    config_path.write_text(json.dumps(config))
    http = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def api(path, data=None, address=addr):
        request = urllib.request.Request(
            "http://" + address + path,
            data=None if data is None else json.dumps(data).encode(),
            headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"},
            method="GET" if data is None else "PUT",
        )
        with http.open(request, timeout=4) as response:
            return json.load(response)

    def monitored(status):
        devices = api("/api/devices?history=0")["devices"]
        assert len(devices) <= 1
        if devices and devices[0]["status"] == status:
            return devices[0]

    def hub():
        return running(binary, ["hub", "--config", "hub.json", "--listen", addr], directory)

    with hub():
        inventory = wait_for("discovery by the signed-in local Tailscale client",
                             lambda: api("/api/tailscale/devices")["devices"])
        self_node, = (node for node in inventory if node["self"])
        assert not any(node["selected"] for node in inventory)
        assert not api("/api/devices")["devices"]
        node_id = self_node["id"]
        assert not api("/api/tailscale/devices", address=viewer_addr)["can_manage"]
        try:
            api("/api/tailscale/selection", {"ids": [node_id]}, address=viewer_addr)
        except urllib.error.HTTPError as error:
            assert error.code == 403
        else:
            raise AssertionError("Viewer listener accepted a selection")
        api("/api/tailscale/selection", {"ids": [node_id], "previous_ids": []})
        wait_for("collector_unavailable (port 7332 must be unused)", lambda: monitored("collector_unavailable"))
        with running(binary, ["collector"], directory):
            device = wait_for("the local collector's hardware metrics", lambda: monitored("online"))
            sample = device["snapshot"]
            assert device["id"] == "ts:" + node_id and sample["id"] == device["id"]
            assert sample["memory"]["total"] > 0 and sample["disks"] and sample["ips"]
            assert any(ip in sample["ips"] for ip in self_node["ips"])
            assert device["history"] == []
            assert api("/api/devices", address=viewer_addr)["devices"][0]["id"] == device["id"]
        last = wait_for("collector stop to reach the dashboard", lambda: monitored("collector_unavailable"))
        last_sample = last["snapshot"]["timestamp"]
        assert last["snapshot"]["id"] == device["id"]
    with hub():
        restored = wait_for("selection and last measurement after Hub restart",
                            lambda: monitored("collector_unavailable"))
        assert restored["snapshot"]["timestamp"] == last_sample
        inventory = api("/api/tailscale/devices")["devices"]
        assert [node["id"] for node in inventory if node["selected"]] == [node_id]
        api("/api/tailscale/selection", {"ids": [], "previous_ids": [node_id]})
        assert not api("/api/devices")["devices"]
    print(f"PASS · {len(inventory)} discovered, only self selected · live metrics · "
          "collector stop · Hub restart · deselection")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="labhub-tailscale-smoke-") as temp:
        exercise(args.binary.resolve(strict=True), Path(temp))
