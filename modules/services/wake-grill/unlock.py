"""Signal Grill's running Hyprland locker, from SSH (forced command) or locally."""

import argparse
import json
import os
from pathlib import Path
import re
import select
import signal
import stat
import subprocess
import sys
import time

SIGUSR1_MASK = 1 << (signal.SIGUSR1 - 1)
ADDRESS = re.compile(r"0x[0-9a-fA-F]+")
SSH_WAIT = 3.0  # The wake relay allows the whole SSH command only 8 seconds.
LOCAL_WAIT = 5.0
LOCAL_RETRY = 10.0


def read_environ(proc):
    return dict(
        item.split(b"=", 1) for item in (proc / "environ").read_bytes().split(b"\0") if b"=" in item
    )


def hyprland_instance(settings):
    instance = os.fsdecode(settings.get(b"HYPRLAND_INSTANCE_SIGNATURE", b""))
    if not instance or "/" in instance or instance in {".", ".."}:
        return None
    return instance


def active_locker(proc, executable, uid):
    if proc.stat().st_uid != uid or (proc / "exe").resolve(strict=True) != executable:
        return False

    # Hyprlock inherits the compositor's instance from the session that
    # started it. Do not target an orphan (or an unrelated Wayland locker).
    instance = hyprland_instance(read_environ(proc))
    if instance is None:
        return False
    socket = Path(f"/run/user/{uid}/hypr") / instance / ".socket.sock"
    return stat.S_ISSOCK(socket.stat().st_mode)


def hyprctl(binary, instance, uid, *args):
    """Best-effort hyprctl call against one compositor instance; None on failure."""
    env = {
        "HYPRLAND_INSTANCE_SIGNATURE": instance,
        "XDG_RUNTIME_DIR": f"/run/user/{uid}",
    }
    try:
        result = subprocess.run(
            [str(binary), *args], env=env, capture_output=True, text=True, timeout=2, check=True
        )
    except (OSError, subprocess.SubprocessError):
        return None
    return result.stdout


def focused_address(binary, instance, uid):
    output = hyprctl(binary, instance, uid, "-j", "activewindow")
    try:
        address = json.loads(output or "")["address"]
    except (ValueError, KeyError, TypeError):
        return None
    return address if isinstance(address, str) and ADDRESS.fullmatch(address) else None


def restore_focus(binary, instance, uid, address):
    """Hyprland refocuses the window under the cursor on unlock, not the previous one."""
    if focused_address(binary, instance, uid) != address:
        # Hyprland 0.57 dispatches Lua expressions. `address` already matched ADDRESS.
        hyprctl(
            binary,
            instance,
            uid,
            "dispatch",
            f'hl.dsp.focus({{ window = "address:{address}" }})',
        )


def exited(fd, timeout):
    poller = select.poll()
    poller.register(fd, select.POLLIN)  # A pidfd becomes readable when the process exits.
    return bool(poller.poll(int(timeout * 1000)))


def request_unlock(executable, *, none_ok=False, wait=0.0, require_exit=False, hyprctl_bin=None):
    """Signal the single ready locker.

    none_ok: no locker at all counts as success (already unlocked).
    wait: seconds to wait for the locker to exit; focus is restored afterwards.
    require_exit: fail when the locker has not exited within wait.
    """
    uid = os.getuid()
    lockers = []
    try:
        for proc in Path("/proc").iterdir():
            if not proc.name.isdecimal():
                continue
            fd = None
            try:
                fd = os.pidfd_open(int(proc.name))
                if not active_locker(proc, executable, uid):
                    continue
                lockers.append((fd, proc))
                fd = None
            except (ProcessLookupError, FileNotFoundError, PermissionError):
                continue
            finally:
                if fd is not None:
                    os.close(fd)
        if not lockers and none_ok:
            return True
        if len(lockers) != 1:
            return False
        fd, proc = lockers[0]
        # Before Hyprlock installs its unlock handler, SIGUSR1 would kill it.
        status = dict(line.split(":", 1) for line in (proc / "status").read_text().splitlines())
        if not (int(status.get("SigCgt", "0"), 16) & SIGUSR1_MASK):
            return False

        instance = focused = None
        if hyprctl_bin is not None and wait:
            instance = hyprland_instance(read_environ(proc))
            focused = focused_address(hyprctl_bin, instance, uid)

        # A pidfd ensures PID reuse cannot cause delivery to another process.
        signal.pidfd_send_signal(fd, signal.SIGUSR1)
        if not wait:
            return True
        if not exited(fd, wait):
            return not require_exit
        if focused is not None:
            restore_focus(hyprctl_bin, instance, uid, focused)
        return True
    except OSError:
        return False
    finally:
        for fd, _ in lockers:
            os.close(fd)


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("executable")
    parser.add_argument("--local", action="store_true", help="unlock the caller's own session")
    parser.add_argument("--hyprctl", help="restore the focused window after unlocking")
    args = parser.parse_args(argv)
    executable = Path(args.executable).resolve()
    hyprctl_bin = Path(args.hyprctl) if args.hyprctl else None

    if not args.local:
        if os.environ.get("SSH_ORIGINAL_COMMAND") != "unlock":
            return 1
        if not request_unlock(executable, wait=SSH_WAIT, hyprctl_bin=hyprctl_bin):
            print("No unique ready Hyprlock instance", file=sys.stderr)
            return 1
        return 0

    # Locally, a locker that is still starting (or a transient duplicate from
    # an idle-lock race) is retried; no locker at all means nothing to unlock.
    deadline = time.monotonic() + LOCAL_RETRY
    while True:
        if request_unlock(
            executable,
            none_ok=True,
            wait=LOCAL_WAIT,
            require_exit=True,
            hyprctl_bin=hyprctl_bin,
        ):
            return 0
        if time.monotonic() >= deadline:
            print("Could not unlock Hyprlock", file=sys.stderr)
            return 1
        time.sleep(0.5)


if __name__ == "__main__":
    sys.exit(main())
