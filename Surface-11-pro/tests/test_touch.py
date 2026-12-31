import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import subprocess
from unittest.mock import MagicMock

spec = importlib.util.spec_from_file_location('touch', Path(__file__).parents[1] / 'input/surface11-touch.py')
touch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(touch)


class KeyboardDetection(unittest.TestCase):
    def device(self, root, number, keys, name='USB keyboard'):
        device = root / f'event{number}/device'
        (device / 'capabilities').mkdir(parents=True)
        bits = sum(1 << key for key in keys)
        words = []
        while bits:
            words.append(f'{bits & ((1 << 64) - 1):x}')
            bits >>= 64
        (device / 'capabilities/key').write_text(' '.join(reversed(words)) or '0')
        (device / 'name').write_text(name)
        return device

    def test_detached_and_hotkey_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.assertEqual(touch.input_modes(root), (True, True))
            self.device(root, 0, [114, 115, 116], 'gpio-keys')
            self.assertEqual(touch.input_modes(root), (True, True))

    def test_real_typing_keyboard(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.device(root, 0, [16, 28, 30, 44, 57, 116])
            self.assertEqual(touch.input_modes(root), (True, False))

    def test_folded_cover_and_external_keyboard(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.device(root, 0, [16, 28, 30, 44, 57], 'Microsoft Surface Keyboard')
            with patch.object(touch, 'tablet_switch', return_value=True):
                self.assertEqual(touch.input_modes(root), (True, True))
                self.device(root, 1, [16, 28, 30, 44, 57], 'USB keyboard')
                self.assertEqual(touch.input_modes(root), (True, False))

    def test_attached_cover_keeps_laptop_mode(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.device(root, 0, [16, 28, 30, 44, 57], 'Microsoft Surface Keyboard')
            with patch.object(touch, 'tablet_switch', return_value=False):
                self.assertEqual(touch.input_modes(root), (False, False))

    def test_virtual_keyd_does_not_count(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.device(root / 'virtual', 0, [16, 28, 30, 44, 57])
            (root / 'event0').symlink_to(root / 'virtual/event0')
            self.assertEqual(touch.input_modes(root), (True, True))


class TabletModeFile(unittest.TestCase):
    def test_replaces_state_and_clears_on_exit(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'tablet'
            touch.write_input_state(path, True)
            self.assertEqual(path.read_text(), '1\n')
            touch.write_input_state(path, False)
            self.assertEqual(path.read_text(), '0\n')
            self.assertEqual(list(path.parent.iterdir()), [path])


class TouchService(unittest.TestCase):
    def test_touch_effects_start_once_and_posture_is_published(self):
        effects = MagicMock()
        effects.poll.return_value = None
        with (
            patch.object(touch, 'write_input_state', return_value=True) as publish,
            patch.object(touch, 'input_modes', side_effect=[(True, True), (True, True), (False, False)]),
            patch.dict(touch.os.environ, {'XDG_RUNTIME_DIR': '/run/user/test', 'HYPRLAND_INSTANCE_SIGNATURE': 'test'}),
            patch.object(touch.subprocess, 'Popen', return_value=effects) as start,
            patch.object(touch.time, 'sleep', side_effect=[None, None, KeyboardInterrupt]),
        ):
            with self.assertRaises(KeyboardInterrupt):
                touch.main()
        scene = Path(touch.__file__).with_name('touch-effects.qml')
        start.assert_called_once_with(['dms', 'qs', '-p', str(scene)])
        self.assertEqual(
            [(call.args[0].name, call.args[1]) for call in publish.call_args_list],
            [('surface11-tablet-test', True), ('surface11-keyboard-test', True),
             ('surface11-tablet-test', False), ('surface11-keyboard-test', False),
             ('surface11-keyboard-test', False), ('surface11-tablet-test', False)],
        )
        effects.terminate.assert_called_once()


if __name__ == '__main__':
    unittest.main()
