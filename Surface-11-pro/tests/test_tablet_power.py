import importlib.util
import io
import json
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


def load_module(name, relative_path):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).parents[1] / "input" / relative_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


power = load_module("power", "surface11-power-button.py")
screenshot = load_module("screenshot", "tabletHome/screenshot.py")
pin = load_module("pin", "tabletHome/pin.py")


class TabletPowerTests(unittest.TestCase):
    def button_events(self, release_time, timeout_before_release=False):
        device = io.BytesIO(power.EVENT.pack(0, 0, power.EV_KEY, power.KEY_POWER, 1)
                            + power.EVENT.pack(0, 0, power.EV_KEY, power.KEY_POWER, 0))
        readable = [([device], [], [])]
        moments = [0, 0, 0.1, 0.1]
        if timeout_before_release:
            readable.append(([], [], []))
            moments.extend([0.9, 0.9])
        readable.extend([([device], [], []), ([device], [], [])])
        moments.extend([release_time, release_time, release_time])
        with (patch.object(power.select, "select", side_effect=readable),
              patch.object(power.time, "monotonic", side_effect=moments),
              patch.object(power, "boot_time", side_effect=[0, 0.1, *([0.9] if timeout_before_release else []),
                                                           release_time, release_time])):
            return list(power.power_events(device))

    def test_tap_toggles_display(self):
        self.assertEqual(self.button_events(0.3), ["toggle"])

    def test_hold_opens_menu_before_release_without_toggling(self):
        self.assertEqual(self.button_events(1.2, timeout_before_release=True), ["menu"])

    def test_lock_waits_for_secure_session(self):
        with (patch.object(power, "ipc", side_effect=["false", "pending", "pending", "locked"]) as ipc,
              patch.object(power.time, "sleep")):
            self.assertTrue(power.secure_lock())
        self.assertEqual(ipc.call_args.args, ("tablet-home", "lockStatus"))

    def test_screenshot_cannot_publish_when_lock_begins_during_capture(self):
        with tempfile.TemporaryDirectory() as temp:
            with (patch.object(screenshot, "wait_for_menu_to_close"),
                  patch.object(screenshot, "require_unlocked",
                               side_effect=[None, RuntimeError("locked")]),
                  patch.object(screenshot.subprocess, "check_output", return_value=temp),
                  patch.object(screenshot.subprocess, "run") as capture):
                with self.assertRaisesRegex(RuntimeError, "locked"):
                    screenshot.main()
            capture.assert_called_once()
            self.assertEqual(list((Path(temp) / "Screenshots").iterdir()), [])

    def test_screenshot_waits_until_power_menu_unmaps(self):
        mapped = {"eDP-1": {"levels": {"3": [{"namespace": screenshot.MENU_NAMESPACE}]}}}
        unmapped = {"eDP-1": {"levels": {"3": []}}}
        with (patch.object(screenshot.subprocess, "check_output",
                           side_effect=[json.dumps(mapped), json.dumps(unmapped)]) as inspect,
              patch.object(screenshot.time, "sleep") as wait):
            screenshot.wait_for_menu_to_close()
        self.assertEqual(inspect.call_count, 2)
        wait.assert_called_once()

    def test_missing_tablet_output_cannot_authorize_capture(self):
        with patch.object(screenshot.subprocess, "check_output", return_value="{}"):
            with self.assertRaises(RuntimeError):
                screenshot.wait_for_menu_to_close()

    def test_mapped_power_menu_cannot_authorize_capture(self):
        mapped = {"eDP-1": {"levels": {"3": [{"namespace": screenshot.MENU_NAMESPACE}]}}}
        with (patch.object(screenshot.subprocess, "check_output", return_value=json.dumps(mapped)),
              patch.object(screenshot.time, "monotonic", side_effect=[0, 0, 4]),
              patch.object(screenshot.time, "sleep")):
            with self.assertRaises(RuntimeError):
                screenshot.wait_for_menu_to_close()

    def test_pin_enrollment_verification_and_removal(self):
        def run(action, digits=b""):
            with patch.object(pin.sys, "stdin", SimpleNamespace(buffer=io.BytesIO(digits + b"\n"))):
                return pin.main(action)

        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, {"XDG_CONFIG_HOME": directory}):
            self.assertEqual(run("status"), 2)
            self.assertEqual(run("set", b"123"), 1)
            self.assertEqual(run("set", b"123456"), 0)
            self.assertEqual(run("status"), 0)
            with patch("builtins.print") as output:
                self.assertEqual(run("length"), 0)
                output.assert_called_once_with(6)
            self.assertEqual(pin.pin_path().stat().st_mode & 0o777, 0o600)
            self.assertNotIn(b"123456", pin.pin_path().read_bytes())
            self.assertEqual(run("verify", b"123456"), 0)
            self.assertEqual(run("verify", b"123457"), 1)
            self.assertEqual(run("clear"), 0)
            self.assertEqual(run("verify", b"123456"), 2)

    def test_old_pin_record_learns_length_only_after_success(self):
        def run(action, digits=b""):
            with patch.object(pin.sys, "stdin", SimpleNamespace(buffer=io.BytesIO(digits + b"\n"))):
                return pin.main(action)

        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, {"XDG_CONFIG_HOME": directory}):
            self.assertEqual(run("set", b"12345678"), 0)
            path = pin.pin_path()
            legacy = path.read_bytes()[1:]
            path.write_bytes(legacy)
            with patch("builtins.print") as output:
                self.assertEqual(run("length"), 0)
                output.assert_called_once_with(0)
            self.assertEqual(run("verify", b"123456"), 1)
            self.assertEqual(path.read_bytes(), legacy)
            self.assertEqual(run("verify", b"12345678"), 0)
            self.assertEqual(path.read_bytes(), bytes([8]) + legacy)
