#!/usr/bin/env python3
"""Apply the Surface keyboard fixes to a staged copy of the pinned DMS plugin."""
from pathlib import Path
import sys


def replace(source, old, new):
    if old not in source and new in source:
        return source
    if source.count(old) != 1:
        raise ValueError("Unsupported Virtual Keyboard source. Restore the pinned plugin first.")
    return source.replace(old, new)


def main(directory):
    changes = {}
    path = directory / "KeyboardWindow.qml"
    changes[path] = """import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Common

PanelWindow {
    id: root
    required property var ydotool
    property bool keyboardVisible: false
    signal keyboardClosed
    signal pinRequested

    function show() { keyboardVisible = true }
    function hide() {
        if (!keyboardVisible)
            return
        keyboardVisible = false
        keyboardClosed()
    }

    visible: keyboardVisible
    color: "transparent"
    anchors.bottom: true
    margins.bottom: 56
    readonly property real cardScale: Math.min(1, (screen?.width ?? card.width) / Math.max(1, card.width))
    implicitWidth: Math.ceil(card.width * cardScale)
    implicitHeight: Math.ceil(card.height * cardScale)
    exclusiveZone: 0
    WlrLayershell.namespace: "dms:plugins:virtualKeyboard"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    KeyboardCard {
        id: card
        anchors.centerIn: parent
        scale: root.cardScale
        ydotool: root.ydotool
        pinned: false
        onPinClicked: root.pinRequested()
        onHideClicked: root.hide()
    }
}
"""
    path = directory / "FloatingKeyboardWindow.qml"
    changes[path] = """import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Common

PanelWindow {
    id: root
    required property var ydotool
    property bool keyboardVisible: false
    signal keyboardClosed
    signal unpinRequested

    function show() { keyboardVisible = true }
    function hide() {
        if (!keyboardVisible)
            return
        keyboardVisible = false
        keyboardClosed()
    }

    visible: keyboardVisible
    color: "transparent"
    anchors { top: true; bottom: true; left: true; right: true }
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "dms:plugins:virtualKeyboard"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region { item: card }

    KeyboardCard {
        id: card
        property real centerX: root.width / 2
        property real centerY: root.height * 0.72
        property real fit: Math.min(1, root.width / Math.max(1, width), root.height / Math.max(1, height))
        scale: fit
        x: Math.max(width * fit / 2, Math.min(root.width - width * fit / 2, centerX)) - width / 2
        y: Math.max(height * fit / 2, Math.min(root.height - height * fit / 2, centerY)) - height / 2
        ydotool: root.ydotool
        pinned: true
        onPinClicked: root.unpinRequested()
        onHideClicked: root.hide()

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            y: 2
            width: parent.width * 0.55
            height: 18
            radius: 7
            color: Theme.surfaceContainerHigh
            Accessible.name: qsTr("Move keyboard")

        DragHandler {
            target: null
            onActiveTranslationChanged: {
                const current = activeTranslation;
                if (active) {
                    card.centerX = Math.max(card.width * card.fit / 2,
                        Math.min(root.width - card.width * card.fit / 2, startX + current.x));
                    card.centerY = Math.max(card.height * card.fit / 2,
                        Math.min(root.height - card.height * card.fit / 2, startY + current.y));
                }
            }
            property real startX: 0
            property real startY: 0
            onActiveChanged: {
                if (active) {
                    startX = card.x + card.width / 2;
                    startY = card.y + card.height / 2;
                }
            }
        }
        }
    }
}
"""
    path = directory / "Key.qml"
    source = path.read_text()
    if "    TapHandler {" not in source:
        source = replace(source, "    MouseArea {\n        anchors.fill: parent",
                         "    TapHandler {\n        gesturePolicy: TapHandler.ReleaseWithinBounds")
        source = replace(source, "        onPressed: {", "        function pressKey() {")
        if "        onCanceled: {" in source:
            start = source.index("        onCanceled: {")
            end = source.index("        onReleased: {", start)
            source = source[:start] + source[end:]
        source = replace(source, "        onReleased: {", """        onTapped: {
            pressKey();
            releaseKey();
        }
        function releaseKey() {""")
    changes[path] = source
    path = directory / "Ydotool.qml"
    source = path.read_text()
    start = source.index("    property var pending: []") if "    property var pending: []" in source else source.index("    function press(keycode)")
    end = source.rindex("\n}")
    changes[path] = source[:start] + """    property var pending: []
    property var pressed: new Set()

    function press(keycode) {
        if (!pressed.has(keycode)) {
            pressed.add(keycode)
            enqueue(keycode + ":1")
        }
    }

    function release(keycode) {
        if (pressed.delete(keycode))
            enqueue(keycode + ":0")
    }

    function releaseShiftKeys() {
        root.shiftMode = 0
        for (const keycode of shiftKeycodes)
            release(keycode)
    }

    function releaseAllKeys() {
        root.shiftMode = 0
        root.heldKeycodes = []
        pending = []
        // Also release keys whose up event was queued but never sent.
        for (const keycode of possiblyDown)
            pending.push(keycode + ":0")
        pressed.clear()
        pump()
    }

    property var possiblyDown: new Set()

    function enqueue(event) {
        pending.push(event)
        if (event.endsWith(":1"))
            possiblyDown.add(Number(event.split(":")[0]))
        pump()
    }

    function pump() {
        if (sender.running || pending.length === 0)
            return
        sender.event = pending.shift()
        sender.running = true
    }

    Process {
        id: sender
        property string event: ""
        command: ["ydotool", "key", event]
        onExited: exitCode => {
            if (exitCode !== 0)
                console.warn("Virtual Keyboard input service failed")
            const keycode = Number(event.split(":")[0])
            if (exitCode === 0 && event.endsWith(":0") && !root.pressed.has(keycode)
                && !root.pending.includes(keycode + ":1"))
                root.possiblyDown.delete(keycode)
            Qt.callLater(root.pump)
        }
    }""" + source[end:]
    for path, content in changes.items():
        path.write_text(content)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
