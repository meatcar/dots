"""End-to-end tests for the multiplexed WebSocket git-push-watch binary under dbus-run-session."""

from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import os
import queue
import select
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
from pathlib import Path
from typing import Any

from dbus_next import PropertyAccess
from dbus_next.aio import MessageBus
from dbus_next.service import ServiceInterface, dbus_property, signal

NM = "org.freedesktop.NetworkManager"
LOGIN = "org.freedesktop.login1"
LOGIN_MANAGER = "org.freedesktop.login1.Manager"
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

SHA_A = "a" * 40
SHA_B = "b" * 40
SHA_C = "c" * 40
SHA_D = "d" * 40
SHA_E = "e" * 40
SECRET_TOKEN = "test-subscriber-token-0123456789abcdef"


class NetworkManager(ServiceInterface):
    def __init__(self, initial_state: int) -> None:
        super().__init__(NM)
        self._state = initial_state

    @dbus_property(access=PropertyAccess.READ)
    def State(self) -> "u":
        return self._state

    @signal()
    def StateChanged(self, state: "u") -> "u":
        self._state = state
        return state


class LoginManager(ServiceInterface):
    def __init__(self) -> None:
        super().__init__(LOGIN_MANAGER)

    @signal()
    def PrepareForSleep(self, start: "b") -> "b":
        return start


def _encode_server_frame(opcode: int, payload: bytes = b"") -> bytes:
    header = bytearray([0x80 | (opcode & 0x0F)])
    n = len(payload)
    if n < 126:
        header.append(n)
    elif n < 65536:
        header.append(126)
        header.extend(struct.pack("!H", n))
    else:
        header.append(127)
        header.extend(struct.pack("!Q", n))
    return bytes(header) + payload


def _read_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError("eof")
        buf.extend(chunk)
    return bytes(buf)


def _read_client_frame(sock: socket.socket) -> tuple[int, bytes]:
    b0, b1 = _read_exact(sock, 2)
    opcode = b0 & 0x0F
    masked = bool(b1 & 0x80)
    length = b1 & 0x7F
    if length == 126:
        (length,) = struct.unpack("!H", _read_exact(sock, 2))
    elif length == 127:
        (length,) = struct.unpack("!Q", _read_exact(sock, 8))
    mask = _read_exact(sock, 4) if masked else b""
    payload = _read_exact(sock, length) if length else b""
    if masked:
        payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    return opcode, payload


class FakeMultiplexedWSServer:
    """In-memory RFC 6455 WebSocket server with Bearer auth, ping/pong, and integer seq replay."""

    def __init__(self, expected_token: str) -> None:
        self._expected_token = expected_token
        self._lock = threading.Lock()
        self._seq = 0
        self._history: list[dict[str, Any]] = []
        self.connections: list[str] = []
        self.rejected_auth = 0
        self.pings_received = 0
        self.active_clients = 0
        self._subs: set[queue.Queue[dict[str, Any] | None]] = set()
        self._stop = threading.Event()
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._sock.bind(("127.0.0.1", 0))
        self._sock.listen(16)
        self._sock.settimeout(0.2)
        self.port = self._sock.getsockname()[1]
        self._thread = threading.Thread(target=self._accept_loop, daemon=True)

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        with self._lock:
            for sub in list(self._subs):
                sub.put(None)
        try:
            self._sock.close()
        except OSError:
            pass
        self._thread.join(timeout=2.0)

    def publish(self, repo: str, ref: str, sha: str) -> str:
        with self._lock:
            self._seq += 1
            event = {
                "seq": self._seq,
                "slug": repo.split("/")[-1],
                "repo": repo,
                "ref": ref,
                "sha": sha,
                "delivery": f"d-{self._seq}",
                "receivedAt": "2026-12-16T20:00:00Z",
            }
            self._history.append(event)
            subs = list(self._subs)
        for sub in subs:
            sub.put(event)
        return str(event["seq"])

    def _replay_after(self, last_id: str) -> list[dict[str, Any]]:
        if not last_id:
            return list(self._history)
        if last_id.isdigit():
            n = int(last_id)
            return [ev for ev in self._history if ev["seq"] > n]
        return [ev for ev in self._history if ev["sha"] != last_id]

    def _accept_loop(self) -> None:
        while not self._stop.is_set():
            try:
                conn, _ = self._sock.accept()
            except TimeoutError:
                continue
            except OSError:
                break
            threading.Thread(
                target=self._handle_client, args=(conn,), daemon=True
            ).start()

    def _handle_client(self, conn: socket.socket) -> None:
        sub: queue.Queue[dict[str, Any] | None] = queue.Queue()
        counted = False
        try:
            conn.settimeout(5.0)
            raw = bytearray()
            while b"\r\n\r\n" not in raw:
                chunk = conn.recv(4096)
                if not chunk:
                    return
                raw.extend(chunk)
            header_bytes = bytes(raw).split(b"\r\n\r\n", 1)[0]
            lines = header_bytes.decode("latin1").split("\r\n")
            headers: dict[str, str] = {}
            for line in lines[1:]:
                if ":" in line:
                    k, v = line.split(":", 1)
                    headers[k.strip().lower()] = v.strip()

            auth = headers.get("authorization", "")
            if auth != f"Bearer {self._expected_token}":
                with self._lock:
                    self.rejected_auth += 1
                conn.sendall(
                    b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                )
                return

            ws_key = headers.get("sec-websocket-key", "")
            accept = base64.b64encode(
                hashlib.sha1((ws_key + WS_GUID).encode("ascii")).digest()
            ).decode("ascii")
            last_id = headers.get("last-event-id", "")

            with self._lock:
                self.connections.append(last_id)
                self.active_clients += 1
                self._subs.add(sub)
                counted = True
                backlog = self._replay_after(last_id)

            conn.sendall(
                (
                    "HTTP/1.1 101 Switching Protocols\r\n"
                    "Upgrade: websocket\r\n"
                    "Connection: Upgrade\r\n"
                    f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
                ).encode("ascii")
            )

            for ev in backlog:
                conn.sendall(_encode_server_frame(0x1, json.dumps(ev).encode("utf-8")))

            while not self._stop.is_set():
                try:
                    item = sub.get_nowait()
                    if item is None:
                        conn.sendall(_encode_server_frame(0x8, b""))
                        break
                    conn.sendall(
                        _encode_server_frame(0x1, json.dumps(item).encode("utf-8"))
                    )
                    continue
                except queue.Empty:
                    pass

                readable, _, _ = select.select([conn], [], [], 0.05)
                if not readable:
                    continue
                opcode, payload = _read_client_frame(conn)
                if opcode == 0x8:  # Close
                    conn.sendall(_encode_server_frame(0x8, b""))
                    break
                if opcode == 0x9:  # Ping
                    with self._lock:
                        self.pings_received += 1
                    conn.sendall(_encode_server_frame(0xA, payload))
                elif opcode == 0x1 and payload == b"ping":
                    with self._lock:
                        self.pings_received += 1
                    conn.sendall(_encode_server_frame(0x1, b"pong"))
        except (EOFError, BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            if counted:
                with self._lock:
                    self._subs.discard(sub)
                    self.active_clients -= 1
            try:
                conn.close()
            except OSError:
                pass


def make_git_repo(path: Path) -> str:
    subprocess.run(["git", "init", "-q", "-b", "main", str(path)], check=True)
    subprocess.run(["git", "-C", str(path), "config", "user.name", "Test"], check=True)
    subprocess.run(
        ["git", "-C", str(path), "config", "user.email", "test@example.invalid"],
        check=True,
    )
    (path / "README.md").write_text("hi\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(path), "add", "README.md"], check=True)
    subprocess.run(
        ["git", "-C", str(path), "commit", "-q", "--no-gpg-sign", "-m", "init"],
        check=True,
    )
    return subprocess.run(
        ["git", "-C", str(path), "rev-parse", "HEAD"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()


async def wait_for(predicate: Any, timeout: float = 5.0) -> None:
    async with asyncio.timeout(timeout):
        while not predicate():
            await asyncio.sleep(0.02)


def read_state(state_file: Path) -> dict[str, Any]:
    if not state_file.is_file():
        return {}
    return json.loads(state_file.read_text(encoding="utf-8"))


async def run(watcher_bin: str, root: Path) -> None:
    bus = await MessageBus().connect()
    nm = NetworkManager(initial_state=20)  # NM_STATE_DISCONNECTED
    login = LoginManager()
    bus.export("/org/freedesktop/NetworkManager", nm)
    bus.export("/org/freedesktop/login1", login)
    await bus.request_name(NM)
    await bus.request_name(LOGIN)

    repo_a = root / "repo-a"
    local_head_a = make_git_repo(repo_a)
    work_b = root / "work-b"
    work_b.mkdir()
    state_file = root / "state" / "state.json"
    token_file = root / "token"
    token_file.write_text("wrong-token\n", encoding="utf-8")
    token_file.chmod(0o600)
    runs_log = root / "runs.jsonl"
    fail_once = root / "fail-once"
    fail_once.write_text("1", encoding="utf-8")

    handler = root / "approved-cmd.py"
    handler.write_text(
        f"#!{sys.executable}\n"
        "import json, os, sys\n"
        "from pathlib import Path\n"
        "sha = os.environ['GIT_PUSH_SHA']\n"
        f"marker = Path({str(fail_once)!r})\n"
        f"if sha == {SHA_E!r} and marker.exists():\n"
        "    marker.unlink()\n"
        "    sys.exit(1)\n"
        "entry = {\n"
        "    'rule': os.environ['GIT_PUSH_RULE'],\n"
        "    'repo': os.environ['GIT_PUSH_REPO'],\n"
        "    'ref': os.environ['GIT_PUSH_REF'],\n"
        "    'sha': sha,\n"
        "    'cwd': os.getcwd(),\n"
        "    'tag': os.environ.get('RULE_TAG', ''),\n"
        "    'argv': sys.argv[1:],\n"
        "}\n"
        f"with open({str(runs_log)!r}, 'a', encoding='utf-8') as f:\n"
        "    f.write(json.dumps(entry) + '\\n')\n",
        encoding="utf-8",
    )
    handler.chmod(0o755)

    ws = FakeMultiplexedWSServer(expected_token=SECRET_TOKEN)
    ws.start()

    config_file = root / "config.json"
    config_file.write_text(
        json.dumps(
            {
                "url": f"ws://127.0.0.1:{ws.port}/events/git",
                "tokenFile": str(token_file),
                "stateFile": str(state_file),
                "pingSec": 1,
                "pongTimeoutSec": 5,
                "maxBackoffSec": 2,
                "rules": [
                    {
                        "name": "alpha",
                        "repo": "owner/alpha",
                        "ref": "refs/heads/main",
                        "repoDir": str(repo_a),
                        "workingDirectory": None,
                        "command": [str(handler), "--mode", "alpha"],
                        "env": {"RULE_TAG": "A"},
                    },
                    {
                        "name": "beta",
                        "repo": "owner/beta",
                        "ref": None,
                        "repoDir": None,
                        "workingDirectory": str(work_b),
                        "command": [str(handler), "--mode", "beta"],
                        "env": {"RULE_TAG": "B"},
                    },
                ],
            }
        ),
        encoding="utf-8",
    )

    env = dict(
        os.environ,
        DBUS_SYSTEM_BUS_ADDRESS=os.environ["DBUS_SESSION_BUS_ADDRESS"],
    )
    proc = await asyncio.create_subprocess_exec(
        watcher_bin,
        "--config",
        str(config_file),
        env=env,
    )

    def read_runs() -> list[dict[str, Any]]:
        if not runs_log.is_file():
            return []
        return [
            json.loads(line)
            for line in runs_log.read_text(encoding="utf-8").splitlines()
            if line
        ]

    try:
        # 1. Starts offline: zero connections while NM is disconnected.
        await asyncio.sleep(0.3)
        assert ws.connections == [] and ws.rejected_auth == 0

        # 2. Come online with bad token: rejected with 401; rotating token file lets next retry succeed!
        nm.StateChanged(70)
        await wait_for(lambda: ws.rejected_auth >= 1)
        assert ws.connections == []
        token_file.write_text(SECRET_TOKEN + "\n", encoding="utf-8")
        await wait_for(lambda: len(ws.connections) == 1)

        # Verify keepalive RFC 6455 Ping/Pong works while idle (pingSec = 1).
        await wait_for(lambda: ws.pings_received >= 1, timeout=3.0)
        assert len(ws.connections) == 1

        # 3. Unmatched repo & wrong ref are ignored (cursor still advances cleanly).
        ws.publish("owner/other", "refs/heads/main", SHA_A)
        c_wrong_ref = ws.publish("owner/alpha", "refs/heads/dev", SHA_A)
        await wait_for(lambda: read_state(state_file).get("lastEventId") == c_wrong_ref)
        assert read_runs() == []

        # Local HEAD push for alpha is skipped without running command.
        c_local = ws.publish("owner/alpha", "refs/heads/main", local_head_a)
        await wait_for(lambda: read_state(state_file).get("lastEventId") == c_local)
        assert read_state(state_file)["rules"]["alpha"] == local_head_a
        assert read_runs() == []
        assert stat.S_IMODE(state_file.stat().st_mode) == 0o600

        # Remote push for alpha runs alpha's approved command; duplicate is deduped.
        c_a = ws.publish("owner/alpha", "refs/heads/main", SHA_A)
        await wait_for(lambda: read_state(state_file).get("lastEventId") == c_a)
        c_a_dup = ws.publish("owner/alpha", "refs/heads/main", SHA_A)
        await wait_for(lambda: read_state(state_file).get("lastEventId") == c_a_dup)
        runs = read_runs()
        assert len(runs) == 1
        assert runs[0]["rule"] == "alpha"
        assert runs[0]["sha"] == SHA_A
        assert runs[0]["tag"] == "A"
        assert runs[0]["argv"] == ["--mode", "alpha"]

        # 4. Go offline: drops socket; misses pushes to BOTH alpha and beta.
        nm.StateChanged(20)
        await wait_for(lambda: ws.active_clients == 0)
        ws.publish("owner/beta", "refs/heads/release", SHA_B)
        c_c = ws.publish("owner/alpha", "refs/heads/main", SHA_C)
        await asyncio.sleep(0.3)
        assert len(ws.connections) == 1

        # 5. Come back online: sends Last-Event-ID=c_a_dup and replays both repos!
        nm.StateChanged(70)
        await wait_for(lambda: read_state(state_file).get("lastEventId") == c_c)
        assert ws.connections[-1] == c_a_dup
        runs = read_runs()
        assert len(runs) == 3
        assert runs[1]["rule"] == "beta"
        assert runs[1]["ref"] == "refs/heads/release"
        assert runs[1]["sha"] == SHA_B
        assert runs[1]["cwd"] == str(work_b)
        assert runs[1]["tag"] == "B"
        assert runs[2]["rule"] == "alpha"
        assert runs[2]["sha"] == SHA_C

        # 6. Suspend/resume via logind PrepareForSleep catches up SHA_D.
        login.PrepareForSleep(True)
        await wait_for(lambda: ws.active_clients == 0)
        c_d = ws.publish("owner/beta", "refs/heads/main", SHA_D)
        await asyncio.sleep(0.3)
        assert len(ws.connections) == 2

        login.PrepareForSleep(False)
        await wait_for(lambda: read_state(state_file).get("lastEventId") == c_d)
        assert ws.connections[-1] == c_c
        assert read_runs()[-1]["sha"] == SHA_D

        # 7. Command failure on SHA_E does not advance state; reconnect retries from c_d.
        c_e = ws.publish("owner/alpha", "refs/heads/main", SHA_E)
        await wait_for(
            lambda: read_state(state_file).get("lastEventId") == c_e, timeout=8.0
        )
        assert ws.connections[-1] == c_d
        assert read_runs()[-1]["sha"] == SHA_E

        # 8. Clean SIGTERM exit.
        proc.terminate()
        rc = await asyncio.wait_for(proc.wait(), timeout=3.0)
        assert rc == 0, f"expected exit 0 on SIGTERM, got {rc}"
    finally:
        if proc.returncode is None:
            proc.terminate()
            await proc.wait()
        ws.stop()
        bus.disconnect()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        asyncio.run(run(sys.argv[1], Path(tmp)))
