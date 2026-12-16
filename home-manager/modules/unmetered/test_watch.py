"""Exercise the watcher and transition helper under dbus-run-session."""

import asyncio
import os
import sys
import tempfile
from pathlib import Path

from dbus_next import PropertyAccess
from dbus_next.aio import MessageBus
from dbus_next.service import ServiceInterface, dbus_property

NM = "org.freedesktop.NetworkManager"


class Manager(ServiceInterface):
    state = 3
    reads = 0

    @dbus_property(access=PropertyAccess.READ)
    def Metered(self) -> "u":
        self.reads += 1
        return self.state

    @dbus_property(access=PropertyAccess.READ)
    def Connectivity(self) -> "u":
        return 4


async def wait_for(check):
    async with asyncio.timeout(5):
        while not check():
            await asyncio.sleep(0.01)


async def run(root):
    bus = await MessageBus().connect()
    manager = Manager(NM)
    bus.export("/org/freedesktop/NetworkManager", manager)
    await bus.request_name(NM)
    env = dict(
        os.environ,
        DBUS_SYSTEM_BUS_ADDRESS=os.environ["DBUS_SESSION_BUS_ADDRESS"],
        XDG_RUNTIME_DIR=str(root),
    )
    log = root / "log"
    log.touch()
    marker = root / "unmetered.suspended" / "active.service"
    watcher = await asyncio.create_subprocess_exec(*sys.argv[1:], env=env)

    async def update(value, invalidate=False):
        reads = manager.reads
        manager.state = value
        if invalidate:
            manager.emit_properties_changed({}, ["Metered"])
        else:
            manager.emit_properties_changed({"Connectivity": 4, "Metered": value})
        await wait_for(lambda: manager.reads > reads)

    try:
        await wait_for(lambda: "suspended" in log.read_text())
        assert marker.exists()
        marker.unlink()  # manual start clears the marker via ExecStartPost
        reads = manager.reads
        manager.emit_properties_changed({"Connectivity": 4})
        manager.emit_properties_changed({}, ["Connectivity"])
        await asyncio.sleep(0.1)
        assert manager.reads == reads
        await update(0)
        await update(1)
        await update(4, invalidate=True)
        await wait_for(lambda: "start unmetered.target" in log.read_text())
        await update(2)

        # A replacement owner need not send PropertiesChanged on startup.
        await bus.release_name(NM)
        manager.state = 1
        await bus.request_name(NM)
        await wait_for(lambda: log.read_text().count("suspended") == 2)
        await update(2)
        await wait_for(lambda: "resumed" in log.read_text())
        assert not marker.exists()
        assert log.read_text().splitlines() == [
            "stop unmetered.target",
            "Metered connection suspended active.service",
            "start unmetered.target",
            "stop unmetered.target",
            "Metered connection suspended active.service",
            "start unmetered.target",
            "start active.service",
            "Unmetered connection resumed active.service",
        ]
    finally:
        if watcher.returncode is None:
            watcher.terminate()
        await watcher.wait()
        bus.disconnect()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as path:
        asyncio.run(run(Path(path)))
