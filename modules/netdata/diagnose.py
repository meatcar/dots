"""Extra diagnostics for Netdata uplink outage transitions only."""

import re
import subprocess
import sys


def diagnose(interface, gateway, event):
    try:
        subprocess.run(
            ["resolvectl", "query", "--cache=no", "--type=A", "example.com."],
            capture_output=True,
            check=True,
            timeout=2,
        )
        dns = "ok"
    except (OSError, subprocess.SubprocessError):
        dns = "failed"

    # Discovery handles the Nokia gateway changing its UPnP port on reconnect.
    wan = "unavailable"
    try:
        status = subprocess.check_output(
            ["upnpc", "-m", interface, "-s"],
            stderr=subprocess.DEVNULL,
            text=True,
            errors="replace",
            timeout=4,
        )
        match = re.search(r"Status\s*:\s*(\w+),\s*uptime=(\d+)s", status)
        if match and re.search(rf"https?://{re.escape(gateway)}[:/]", status):
            wan = f"{match[1]} uptime={match[2]}s"
    except (OSError, subprocess.SubprocessError):
        # UPnP is optional, especially on hotspots or during a router restart.
        pass
    print(
        f"connectivity: {event} dev={interface} gateway={gateway} dns={dns} wan={wan}",
        file=sys.stderr,
    )


if __name__ == "__main__":
    diagnose(*sys.argv[1:])
