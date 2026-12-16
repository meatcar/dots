"""Exercise the compiled proxy against two private buses and a fake logind."""

import asyncio
import os
import sys
from contextlib import asynccontextmanager
from tempfile import NamedTemporaryFile

from dbus_next import DBusError, Message, MessageType, Variant
from dbus_next.aio import MessageBus

LOGIN = "org.freedesktop.login1"
BASE = "/org/freedesktop/login1"
SESSION = BASE + "/session/test"
SAVER = "org.gnome.ScreenSaver"
PATH = "/org/gnome/ScreenSaver"
PROPS = "org.freedesktop.DBus.Properties"


@asynccontextmanager
async def private_bus():
    # No system configuration or service activation on either private bus.
    with NamedTemporaryFile(mode="w") as config:
        config.write("""<busconfig>
          <listen>unix:tmpdir=/tmp</listen>
          <policy context="default">
            <allow user="*"/><allow own="*"/>
            <allow send_destination="*"/><allow receive_sender="*"/>
          </policy>
        </busconfig>""")
        config.flush()
        daemon = await asyncio.create_subprocess_exec(
            "dbus-daemon",
            f"--config-file={config.name}",
            "--nofork",
            "--print-address=1",
            stdout=asyncio.subprocess.PIPE,
        )
        address = (await daemon.stdout.readline()).decode().strip()
    try:
        assert address.startswith("unix:")
        bus = await MessageBus(bus_address=address).connect()
        try:
            yield bus, address
        finally:
            bus.disconnect()
    finally:
        if daemon.returncode is None:
            daemon.terminate()
        await daemon.wait()


async def main():
    async with (
        private_bus() as (system, system_addr),
        private_bus() as (user, user_addr),
    ):
        locks = []

        def logind(m):
            if m.message_type != MessageType.METHOD_CALL:
                return
            if m.path == BASE and m.member == "GetSession" and m.body == ["auto"]:
                return Message.new_method_return(m, "o", [SESSION])
            if m.path != SESSION:
                return
            if (
                m.interface == PROPS
                and m.member == "Get"
                and m.body == [LOGIN + ".Session", "LockedHint"]
            ):
                return Message.new_method_return(m, "v", [Variant("b", True)])
            if m.interface == LOGIN + ".Session" and m.member == "Lock":
                locks.append(m.path)
                return Message.new_method_return(m)

        system.add_message_handler(logind)
        await system.request_name(LOGIN)
        proc = await asyncio.create_subprocess_exec(
            sys.argv[1],
            env=dict(
                os.environ,
                DBUS_SYSTEM_BUS_ADDRESS=system_addr,
                DBUS_SESSION_BUS_ADDRESS=user_addr,
            ),
        )
        try:
            while True:
                assert proc.returncode is None, proc.returncode
                try:
                    node = await user.introspect(SAVER, PATH)
                    break
                except DBusError as e:
                    if e.type != "org.freedesktop.DBus.Error.ServiceUnknown":
                        raise
                    await asyncio.sleep(0.02)
            saver = user.get_proxy_object(SAVER, PATH, node).get_interface(SAVER)
            events = asyncio.Queue()
            saver.on_active_changed(events.put_nowait)
            assert await saver.call_get_active() is True

            async def emit(member, path=SESSION):
                await system.send(Message.new_signal(path, LOGIN + ".Session", member))

            # Wrong-session and duplicate signals must not cause extra transitions.
            await emit("Unlock", BASE + "/session/other")
            await emit("Lock")
            await emit("Unlock")
            assert await events.get() is False
            assert await saver.call_get_active() is False
            await saver.call_lock()
            assert locks == [SESSION]
            await emit("Lock")
            assert await events.get() is True
            await system.send(
                Message.new_signal(
                    SESSION,
                    PROPS,
                    "PropertiesChanged",
                    "sa{sv}as",
                    [
                        LOGIN + ".Session",
                        {
                            "Active": Variant("b", True),
                            "LockedHint": Variant("b", False),
                        },
                        [],
                    ],
                )
            )
            assert await events.get() is False
            assert await saver.call_get_active() is False
            assert events.empty()

            await system.release_name(LOGIN)
            assert await proc.wait() == 1
        finally:
            if proc.returncode is None:
                proc.terminate()
                await proc.wait()


asyncio.run(asyncio.wait_for(main(), timeout=10))
