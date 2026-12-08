import signal
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import unlock


class UnlockTests(unittest.TestCase):
    def test_refuses_other_ssh_commands(self):
        with patch.dict(unlock.os.environ, {"SSH_ORIGINAL_COMMAND": "sh"}), patch.object(
            unlock, "request_unlock"
        ) as request:
            self.assertEqual(unlock.main(["/hyprlock"]), 1)
            request.assert_not_called()

    def test_ssh_mode_waits_and_restores_focus_binary(self):
        with patch.dict(unlock.os.environ, {"SSH_ORIGINAL_COMMAND": "unlock"}), patch.object(
            unlock, "request_unlock", return_value=True
        ) as request:
            self.assertEqual(unlock.main(["/hyprlock", "--hyprctl", "/hyprctl"]), 0)
            request.assert_called_once_with(
                Path("/hyprlock"), wait=unlock.SSH_WAIT, hyprctl_bin=Path("/hyprctl")
            )

    def test_local_mode_needs_no_ssh_command_and_treats_no_locker_as_success(self):
        with patch.dict(unlock.os.environ, {}, clear=True), patch.object(
            unlock, "request_unlock", return_value=True
        ) as request:
            self.assertEqual(unlock.main(["/hyprlock", "--local"]), 0)
            self.assertTrue(request.call_args.kwargs["none_ok"])
            self.assertTrue(request.call_args.kwargs["require_exit"])

    def test_local_mode_retries_then_fails(self):
        with (
            patch.object(unlock, "request_unlock", side_effect=[False, False, True]) as request,
            patch.object(unlock.time, "sleep") as sleep,
        ):
            self.assertEqual(unlock.main(["/hyprlock", "--local"]), 0)
            self.assertEqual(request.call_count, 3)
            self.assertEqual(sleep.call_count, 2)
        ticks = iter([0.0, 5.0, 11.0])
        with (
            patch.object(unlock, "request_unlock", return_value=False) as request,
            patch.object(unlock.time, "sleep"),
            patch.object(unlock.time, "monotonic", side_effect=lambda: next(ticks)),
        ):
            self.assertEqual(unlock.main(["/hyprlock", "--local"]), 1)
            self.assertEqual(request.call_count, 2)

    def test_requires_one_locker_with_a_handler(self):
        cases = [(0, True, False), (1, False, False), (1, True, True), (2, True, False)]
        for count, catches_signal, expected in cases:
            with self.subTest(count=count, catches_signal=catches_signal):
                with tempfile.TemporaryDirectory() as tmp:
                    proc = Path(tmp)
                    for i in range(count):
                        process = proc / str(100 + i)
                        process.mkdir()
                        mask = unlock.SIGUSR1_MASK if catches_signal else 0
                        (process / "status").write_text(f"Name: hyprlock\nSigCgt: {mask:x}\n")
                    with (
                        patch.object(unlock, "Path", return_value=proc),
                        patch.object(unlock, "active_locker", return_value=True),
                        patch.object(unlock.os, "pidfd_open", side_effect=lambda pid: pid + 1000),
                        patch.object(unlock.os, "close") as close,
                        patch.object(unlock.signal, "pidfd_send_signal") as send,
                    ):
                        self.assertEqual(unlock.request_unlock(Path("/hyprlock")), expected)
                    if expected:
                        send.assert_called_once_with(1100, signal.SIGUSR1)
                    else:
                        send.assert_not_called()
                    self.assertEqual(close.call_count, count)

    def locked_session(self, tmp, **kwargs):
        proc = Path(tmp)
        process = proc / "100"
        process.mkdir()
        (process / "status").write_text(f"SigCgt: {unlock.SIGUSR1_MASK:x}\n")
        (process / "environ").write_bytes(b"HYPRLAND_INSTANCE_SIGNATURE=abc\0")
        return (
            patch.object(unlock, "Path", return_value=proc),
            patch.object(unlock, "active_locker", return_value=True),
            patch.object(unlock.os, "pidfd_open", return_value=1100),
            patch.object(unlock.os, "close"),
            patch.object(unlock.signal, "pidfd_send_signal"),
        )

    def test_no_locker_is_success_only_when_requested(self):
        with tempfile.TemporaryDirectory() as tmp:
            with patch.object(unlock, "Path", return_value=Path(tmp)):
                self.assertFalse(unlock.request_unlock(Path("/hyprlock")))
                self.assertTrue(unlock.request_unlock(Path("/hyprlock"), none_ok=True))

    def test_restores_previous_focus_after_the_locker_exits(self):
        with tempfile.TemporaryDirectory() as tmp:
            patches = self.locked_session(tmp)
            with (
                patches[0], patches[1], patches[2], patches[3], patches[4],
                patch.object(unlock, "focused_address", side_effect=["0x1", "0x2"]),
                patch.object(unlock, "hyprctl") as ctl,
                patch.object(unlock, "exited", return_value=True),
            ):
                self.assertTrue(
                    unlock.request_unlock(Path("/hyprlock"), wait=1, hyprctl_bin=Path("/hyprctl"))
                )
                ctl.assert_called_once_with(
                    Path("/hyprctl"),
                    "abc",
                    unlock.os.getuid(),
                    "dispatch",
                    'hl.dsp.focus({ window = "address:0x1" })',
                )

    def test_does_not_refocus_when_focus_survived_or_lock_stayed(self):
        for exits, now in [(True, "0x1"), (False, "0x2")]:
            with self.subTest(exits=exits), tempfile.TemporaryDirectory() as tmp:
                patches = self.locked_session(tmp)
                with (
                    patches[0], patches[1], patches[2], patches[3], patches[4],
                    patch.object(unlock, "focused_address", side_effect=["0x1", now]),
                    patch.object(unlock, "hyprctl") as ctl,
                    patch.object(unlock, "exited", return_value=exits),
                ):
                    result = unlock.request_unlock(
                        Path("/hyprlock"), wait=1, require_exit=True, hyprctl_bin=Path("/hyprctl")
                    )
                    self.assertEqual(result, exits)
                    ctl.assert_not_called()

    def test_focus_lookup_rejects_unexpected_output(self):
        for output in [None, "", "{}", "[]", '{"address": "0x1; rm"}', '{"address": 5}']:
            with self.subTest(output=output), patch.object(unlock, "hyprctl", return_value=output):
                self.assertIsNone(unlock.focused_address(Path("/hyprctl"), "abc", 1000))
        with patch.object(unlock, "hyprctl", return_value='{"address": "0xAb12"}'):
            self.assertEqual(unlock.focused_address(Path("/hyprctl"), "abc", 1000), "0xAb12")


if __name__ == "__main__":
    unittest.main()
