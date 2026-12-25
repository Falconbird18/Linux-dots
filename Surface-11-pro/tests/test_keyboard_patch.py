import importlib.util
from pathlib import Path
import tempfile
import unittest


script = Path(__file__).parents[1] / "input" / "patch-virtual-keyboard.py"
spec = importlib.util.spec_from_file_location("keyboard_patch", script)
keyboard_patch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(keyboard_patch)


class KeyboardPatchTests(unittest.TestCase):
    def test_docked_keyboard_does_not_take_focus_and_patch_is_repeatable(self):
        with tempfile.TemporaryDirectory() as folder:
            stage = Path(folder)
            window = stage / "KeyboardWindow.qml"
            window.write_text(
                '    visible: keyboardVisible\n'
                '    WlrLayershell.keyboardFocus: root.keyboardVisible ? '
                'WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None\n'
            )
            (stage / "Key.qml").write_text(
                '    MouseArea {\n        anchors.fill: parent\n'
                '        onPressed: {}\n        onReleased: {}\n    }\n'
            )
            (stage / "Ydotool.qml").write_text('Item {\n    function press(keycode) {}\n}\n')
            keyboard_patch.main(stage)
            first = window.read_text()
            sender = (stage / "Ydotool.qml").read_text()
            self.assertIn("implicitWidth: Math.ceil(card.width * cardScale)", first)
            self.assertNotIn("mask:", first)
            self.assertIn("keyboardFocus: WlrKeyboardFocus.None", first)
            self.assertNotIn("WlrKeyboardFocus.OnDemand", first)
            keyboard_patch.main(stage)
            self.assertEqual(first, window.read_text())
            self.assertEqual(sender, (stage / "Ydotool.qml").read_text())
