"""Exercise the plugin with an isolated tmux server and loopback-only API."""

import fcntl
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

BUCKET = "/api/0/buckets/aw-watcher-tmux"
buckets = []
heartbeats = []


class ActivityWatch(BaseHTTPRequestHandler):
    def respond(self, status):
        self.send_response(status)
        self.end_headers()

    def do_GET(self):
        assert self.path == BUCKET
        self.respond(200 if buckets else 404)

    def do_POST(self):
        assert self.headers.get_content_type() == "application/json"
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == BUCKET:
            buckets.append(payload)
            self.respond(200)
        else:
            assert self.path == BUCKET + "/heartbeat?pulsetime=42.5"
            heartbeats.append(payload)
            rejected = payload["data"]["session_name"] == "bad"
            self.respond(400 if rejected else 500 if len(heartbeats) == 1 else 200)


def wait_for(predicate):
    deadline = time.monotonic() + 5
    while not predicate():
        if time.monotonic() >= deadline:
            raise TimeoutError((buckets, heartbeats))
        time.sleep(0.02)


def check(root, api):
    socket = root / "test,socket"
    cmd = ["tmux", "-S", str(socket), "-f", "/dev/null"]
    os.environ.pop("TMUX", None)
    os.environ.update(
        HOME=str(root), XDG_RUNTIME_DIR=str(root), SHELL=shutil.which("sh")
    )

    def tmux(*args):
        return subprocess.check_output([*cmd, *args], text=True, timeout=5).strip()

    # -D starts with no sessions, as on a socket managed by systemd.
    with subprocess.Popen([*cmd, "-D"], cwd=root) as server:
        log = root / "aw-watcher-tmux" / f"{server.pid}.log"
        try:
            wait_for(socket.exists)
            tmux("set", "-g", "@aw-watcher-tmux-host", "127.0.0.1")
            tmux("set", "-g", "@aw-watcher-tmux-port", str(api.server_port))
            tmux("set", "-g", "@aw-watcher-tmux-poll-interval", "0.1")
            tmux("set", "-g", "@aw-watcher-tmux-pulsetime", "42.5")
            assert not tmux("run-shell", sys.argv[1])
            wait_for(lambda: len(buckets) == 1)
            assert buckets == [
                {
                    "client": "aw-watcher-tmux",
                    "type": "tmux.sessions",
                    "hostname": tmux("display", "-p", "#{host}"),
                }
            ]
            name = 'héllo "world"'
            tmux("new", "-d", "-s", name, "-n", "one", "-c", str(root), "sleep", "60")
            wait_for(lambda: len(heartbeats) >= 2)
            for event in heartbeats:
                assert event["duration"] == 0 and event["timestamp"].endswith("Z")
                data = event["data"]
                assert data["session_name"] == data["title"] == name
                assert data["window_name"] == "one"
                assert "pane_title" in data and "pane_current_command" in data
                assert Path(data["pane_current_path"]).resolve() == root.resolve()

            # Reload while idle, then create a new session. Only one new
            # heartbeat should arrive, even across multiple extra polls.
            assert not tmux("run-shell", sys.argv[1])
            tmux("new", "-d", "-s", "second", "-c", str(root), "sleep", "60")
            wait_for(lambda: len(heartbeats) >= 3)
            time.sleep(0.4)
            assert [h["data"]["session_name"] for h in heartbeats] == [
                name,
                name,
                "second",
            ]

            # A real client attach advances session_activity (whole seconds).
            tmux("select-pane", "-t", "second", "-T", 'new "title" \\ test')
            title = tmux("display", "-p", "-t", "second", "#{pane_title}")
            time.sleep(1)
            subprocess.run(
                [*cmd, "-C", "attach", "-t", "second"],
                input=b"detach-client\n",
                stdout=subprocess.DEVNULL,
                timeout=5,
                check=True,
            )
            wait_for(lambda: len(heartbeats) >= 4)
            assert heartbeats[3]["data"]["pane_title"] == title

            # One permanently rejected session cannot block the rest.
            tmux("new", "-d", "-s", "bad", "sleep", "60")
            wait_for(
                lambda: any(h["data"]["session_name"] == "bad" for h in heartbeats)
            )
            tmux("new", "-d", "-s", "later", "sleep", "60")
            wait_for(
                lambda: any(h["data"]["session_name"] == "later" for h in heartbeats)
            )
        finally:
            server.terminate()
            server.wait(timeout=5)
            if log.exists():
                print(log.read_text(), file=sys.stderr)

        # The watcher must stop and release the lock when the server exits.
        with log.open() as file:

            def stopped():
                try:
                    fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    return False
                return True

            wait_for(stopped)


with ThreadingHTTPServer(("127.0.0.1", 0), ActivityWatch) as api:
    threading.Thread(target=api.serve_forever, daemon=True).start()
    with tempfile.TemporaryDirectory() as directory:
        check(Path(directory), api)
